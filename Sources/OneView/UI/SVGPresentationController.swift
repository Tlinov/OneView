import AppKit
import Foundation
import UniformTypeIdentifiers
@preconcurrency import WebKit

@MainActor
final class SVGPresentationController: NSObject, ObservableObject {
    @Published private(set) var document: SVGDocument
    @Published private(set) var isPlaying: Bool
    @Published private(set) var hasAnimation: Bool

    let canvasView: SVGCanvasView

    private let webView: OneViewSVGWebView
    private var preparationTask: Task<Void, Error>?
    private var recoveryTask: Task<Void, Never>?
    private var lastNavigationError: Error?
    private var isPrepared = false
    private var isInvalidated = false
    private var isWindowMorphing = false
    private lazy var viewportTransaction = SVGViewportTransaction(
        webView: webView,
        canvasView: canvasView
    )

    init(document: SVGDocument, autoplay: Bool) {
        self.document = document
        isPlaying = autoplay
        hasAnimation = false
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        webView = OneViewSVGWebView(frame: .zero, configuration: configuration)
        canvasView = SVGCanvasView(webView: webView)
        super.init()

        canvasView.frame.size = document.sourceGeometry.size
        canvasView.layoutSubtreeIfNeeded()

        webView.navigationDelegate = self
        webView.allowsMagnification = false
        webView.underPageBackgroundColor = .clear
        canvasView.windowTargetChanged = { [weak self] isActive in
            self?.setWindowMorphing(isActive)
        }
        canvasView.viewportTransaction = viewportTransaction
        canvasView.inputSurface.assetURL = document.url
        canvasView.inputSurface.copyToPasteboard = { [weak self] pasteboard in
            self?.copyDocument(to: pasteboard) == true
        }
    }

    func prepare() async throws {
        if isPrepared { return }
        if let preparationTask {
            try await preparationTask.value
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { throw CancellationError() }
            try await loadUntilFirstFrame()
        }
        preparationTask = task
        do {
            try await task.value
            preparationTask = nil
        } catch {
            preparationTask = nil
            throw error
        }
    }

    func togglePlayback() {
        guard hasAnimation else { return }
        isPlaying.toggle()
        applyPlaybackState()
    }

    func pause() {
        guard isPlaying else { return }
        isPlaying = false
        applyPlaybackState()
    }

    func move(to url: URL) {
        document = document.moved(to: url)
        canvasView.inputSurface.assetURL = document.url
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        preparationTask?.cancel()
        preparationTask = nil
        recoveryTask?.cancel()
        recoveryTask = nil
        viewportTransaction.invalidate()
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    func runtimeState() async throws -> RuntimeState {
        let value = try await webView.evaluateJavaScript(
            """
            (() => {
              const root = document.documentElement;
              if (document.readyState !== 'complete'
                  || !root
                  || root.localName?.toLowerCase() !== 'svg') {
                return { ready: false, hasAnimation: false };
              }
              const smil = document.querySelector('animate, animateMotion, animateTransform, set');
              const animations = document.getAnimations ? document.getAnimations() : [];
              return {
                ready: true,
                hasAnimation: Boolean(smil || animations.length)
              };
            })()
            """
        )
        guard let payload = value as? [String: Any] else {
            return RuntimeState(ready: false, hasAnimation: false)
        }
        return RuntimeState(
            ready: payload["ready"] as? Bool ?? false,
            hasAnimation: payload["hasAnimation"] as? Bool ?? false
        )
    }

    func evaluateInSVGDocument(_ expression: String) async throws -> Any? {
        let expressionData = try JSONSerialization.data(withJSONObject: [expression])
        guard let expressionArray = String(bytes: expressionData, encoding: .utf8) else {
            throw PresentationPreparationError.renderingFailed
        }
        let expressionJSON = String(expressionArray.dropFirst().dropLast())
        return try await webView.evaluateJavaScript(
            "window.eval(\(expressionJSON))"
        )
    }

    private func loadUntilFirstFrame() async throws {
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "PrepareSurface",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("PrepareSurface", interval) }

        try Task.checkCancellation()
        guard !isInvalidated else { throw CancellationError() }
        let networkIsolationRule = try await SVGWebIsolation.networkBlockRule()
        webView.configuration.userContentController.removeAllContentRuleLists()
        webView.configuration.userContentController.add(networkIsolationRule)
        lastNavigationError = nil
        webView.loadFileURL(
            document.url,
            allowingReadAccessTo: document.url.deletingLastPathComponent()
        )

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(8))
        while clock.now < deadline {
            try Task.checkCancellation()
            if let lastNavigationError { throw lastNavigationError }
            if webView.url?.standardizedFileURL == document.url {
                if let state = try? await runtimeState() {
                    if state.ready {
                        hasAnimation = state.hasAnimation
                        if !hasAnimation { isPlaying = false }
                        _ = try await webView.evaluateJavaScript(playbackStateScript)
                        _ = try await webView.evaluateJavaScript(morphStateScript)
                        try await prepareFirstCompositorFrame()
                        isPrepared = true
                        return
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw PresentationPreparationError.timedOut
    }

    private func setWindowMorphing(_ isActive: Bool) {
        guard isWindowMorphing != isActive else { return }
        isWindowMorphing = isActive
        applyMorphState()
    }

    private func prepareFirstCompositorFrame() async throws {
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "FirstExactFrame",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("FirstExactFrame", interval) }

        let bounds = webView.bounds
        guard bounds.width > 0, bounds.height > 0 else {
            throw PresentationPreparationError.renderingFailed
        }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = bounds
        let snapshot = try await webView.takeSnapshot(configuration: configuration)
        guard snapshot.size.width > 0, snapshot.size.height > 0 else {
            throw PresentationPreparationError.renderingFailed
        }
    }

    private func applyPlaybackState() {
        evaluate(playbackStateScript)
    }

    private var playbackStateScript: String {
        """
        (() => {
          const root = document.documentElement;
          const playing = \(isPlaying ? "true" : "false");
          if (playing) root?.unpauseAnimations?.();
          else root?.pauseAnimations?.();
          for (const animation of (document.getAnimations?.() || [])) {
            if (playing) animation.play(); else animation.pause();
          }
        })()
        """
    }

    private func applyMorphState() {
        evaluate(morphStateScript)
    }

    private var morphStateScript: String {
        """
        (() => {
          const root = document.documentElement;
          if (!root) return;
          if (\(isWindowMorphing ? "true" : "false")) {
            if (!Object.prototype.hasOwnProperty.call(window, '__oneviewAspectRatio')) {
              window.__oneviewAspectRatio = root.hasAttribute('preserveAspectRatio')
                ? root.getAttribute('preserveAspectRatio') : null;
            }
            root.setAttribute('preserveAspectRatio', 'none');
          } else if (Object.prototype.hasOwnProperty.call(window, '__oneviewAspectRatio')) {
            if (window.__oneviewAspectRatio === null) root.removeAttribute('preserveAspectRatio');
            else root.setAttribute('preserveAspectRatio', window.__oneviewAspectRatio);
            delete window.__oneviewAspectRatio;
          }
        })()
        """
    }

    private func evaluate(_ script: String) {
        guard isPrepared, !isInvalidated else { return }
        webView.evaluateJavaScript(script) { _, _ in }
    }

    private func copyDocument(to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        let wroteURL = pasteboard.writeObjects([document.url as NSURL])
        let svgType = NSPasteboard.PasteboardType(UTType.svg.identifier)
        let wroteSVG = pasteboard.setData(document.sourceData, forType: svgType)
        if let source = String(data: document.sourceData, encoding: .utf8) {
            pasteboard.setString(source, forType: .string)
        }
        return wroteURL || wroteSVG
    }

    struct RuntimeState: Equatable {
        let ready: Bool
        let hasAnimation: Bool
    }
}

extension SVGPresentationController: WKNavigationDelegate {
    func webView(
        _: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping @MainActor (
            WKNavigationActionPolicy,
            WKWebpagePreferences
        ) -> Void
    ) {
        preferences.allowsContentJavaScript = true
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel, preferences)
            return
        }

        let allowed = navigationAction.targetFrame?.isMainFrame != false
            && url.standardizedFileURL == document.url
        decisionHandler(allowed ? .allow : .cancel, preferences)
    }

    func webView(_: WKWebView, didFail _: WKNavigation!, withError error: Error) {
        recordNavigationError(error)
    }

    func webView(
        _: WKWebView,
        didFailProvisionalNavigation _: WKNavigation!,
        withError error: Error
    ) {
        recordNavigationError(error)
    }

    func webViewWebContentProcessDidTerminate(_: WKWebView) {
        guard isPrepared, !isInvalidated else { return }
        isPrepared = false
        preparationTask = nil
        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            guard let self else { return }
            try? await prepare()
        }
    }

    private func recordNavigationError(_ error: Error) {
        if (error as? URLError)?.code == .cancelled { return }
        lastNavigationError = error
    }
}

@MainActor
private enum SVGWebIsolation {
    private static var cachedRule: WKContentRuleList?
    private static var inFlightRule: Task<WKContentRuleList, Error>?

    static func networkBlockRule() async throws -> WKContentRuleList {
        if let cachedRule { return cachedRule }
        if let inFlightRule { return try await inFlightRule.value }
        let task = Task { @MainActor in
            try await compileNetworkBlockRule()
        }
        inFlightRule = task
        do {
            let rule = try await task.value
            cachedRule = rule
            inFlightRule = nil
            return rule
        } catch {
            inFlightRule = nil
            throw error
        }
    }

    private static func compileNetworkBlockRule() async throws -> WKContentRuleList {
        let source = """
        [
          {
            "trigger": { "url-filter": "^http" },
            "action": { "type": "block" }
          },
          {
            "trigger": { "url-filter": "^ws" },
            "action": { "type": "block" }
          },
          {
            "trigger": { "url-filter": "^ftp" },
            "action": { "type": "block" }
          }
        ]
        """
        return try await withCheckedThrowingContinuation { continuation in
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "com.oneview.viewer.svg-network-isolation-v1",
                encodedContentRuleList: source
            ) { rule, error in
                if let rule {
                    continuation.resume(returning: rule)
                } else {
                    continuation.resume(throwing: error ?? PresentationPreparationError.renderingFailed)
                }
            }
        }
    }
}

final class SVGCanvasView: NSView {
    let inputSurface = CanvasImageView()
    var windowTargetChanged: (Bool) -> Void = { _ in }
    fileprivate weak var viewportTransaction: SVGViewportTransaction?

    private let webView: WKWebView

    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true
        webView.frame = bounds
        webView.autoresizingMask = [.width, .height]
        addSubview(webView)
        inputSurface.setAccessibilityRole(.image)
        inputSurface.frame = bounds
        inputSurface.autoresizingMask = [.width, .height]
        addSubview(inputSurface)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool {
        true
    }

    override func layout() {
        super.layout()
        webView.frame = bounds
        inputSurface.frame = bounds
        viewportTransaction?.synchronizeTransitionViewFrame()
    }

    var hasMagnificationTransitionBuffer: Bool {
        viewportTransaction?.hasTransitionBuffer == true
    }

    var lastZoomRefinementUsedBuffer: Bool {
        viewportTransaction?.lastRefinementUsedBuffer == true
    }
}

final class OneViewSVGWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        guard let outerScrollView = enclosingImageCanvasScrollView else {
            super.scrollWheel(with: event)
            return
        }
        outerScrollView.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        guard let outerScrollView = enclosingImageCanvasScrollView else {
            super.magnify(with: event)
            return
        }
        outerScrollView.magnify(with: event)
    }
}

extension SVGCanvasView: ImageCanvasWindowTargetResponding {
    func imageCanvasWindowTargetDidChange(isActive: Bool) {
        windowTargetChanged(isActive)
    }
}

extension SVGCanvasView: ImageCanvasDocumentScaling {
    func imageCanvasSetMagnification(_ magnification: CGFloat, centeredAt point: CGPoint) {
        guard magnification.isFinite, magnification > 0 else { return }
        if let viewportTransaction {
            viewportTransaction.setImmediately(magnification, centeredAt: point)
        } else {
            webView.setMagnification(magnification, centeredAt: point)
        }
    }

    var renderingMagnification: CGFloat {
        webView.magnification
    }
}

extension SVGCanvasView: ImageCanvasDeferredDocumentScaling {
    var imageCanvasLayoutMagnification: CGFloat {
        viewportTransaction?.layoutMagnification ?? webView.magnification
    }

    var imageCanvasNeedsMagnificationRefinement: Bool {
        viewportTransaction?.needsRefinement == true
    }

    func imageCanvasRefineMagnification(
        _ magnification: CGFloat,
        applyGeometry: @escaping @MainActor () -> CGPoint?,
        completion: @escaping @MainActor () -> Void
    ) {
        guard let viewportTransaction else {
            if let point = applyGeometry() {
                webView.setMagnification(magnification, centeredAt: point)
            }
            completion()
            return
        }
        viewportTransaction.refine(
            to: magnification,
            applyGeometry: applyGeometry,
            completion: completion
        )
    }
}
