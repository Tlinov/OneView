import AppKit
import Foundation
import UniformTypeIdentifiers
@preconcurrency import WebKit

@MainActor
final class SVGPresentationController: NSObject, ObservableObject {
    typealias SessionFailureHandler = @MainActor (Error) -> Void

    let source: SVGPreparedSource
    @Published private(set) var fileURL: URL
    @Published private(set) var isPlaying: Bool
    @Published private(set) var hasAnimation: Bool

    let canvasView: SVGCanvasView

    private let webView: OneViewSVGWebView
    private let resourceHandler: SVGResourceSchemeHandler
    private let scriptPolicy: SVGScriptPolicy
    private let frameProbe: WebKitFrameProbe
    private let readinessPolicy: SVGReadinessPolicy
    private var preparationTask: Task<Void, Error>?
    private var recoveryTask: Task<Void, Never>?
    private var viewportRecoveryTask: Task<Void, Never>?
    private var viewportRecoveryRevision: UInt64 = 0
    private var sessionFailureHandler: SessionFailureHandler?
    private var terminalSessionFailure: Error?
    private var navigationGate: SVGNavigationGate?
    private var isPrepared = false
    private var isInvalidated = false
    private var isWindowMorphing = false
    private lazy var viewportTransaction = SVGViewportTransaction(
        webView: webView,
        canvasView: canvasView,
        frameProbe: frameProbe,
        readinessPolicy: readinessPolicy,
        recoveryRequest: { [weak self] magnification in
            self?.beginViewportRecovery(at: magnification)
        }
    )

    init(
        source: SVGPreparedSource,
        autoplay: Bool,
        scriptPolicy: SVGScriptPolicy = .isolated,
        frameProbe: WebKitFrameProbe = WebKitFrameProbe(),
        readinessPolicy: SVGReadinessPolicy = .production
    ) {
        self.source = source
        fileURL = source.sourceURL
        self.scriptPolicy = scriptPolicy
        self.frameProbe = frameProbe
        self.readinessPolicy = readinessPolicy
        isPlaying = autoplay
        hasAnimation = false
        let resourceHandler = SVGResourceSchemeHandler(source: source)
        self.resourceHandler = resourceHandler
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = scriptPolicy.allowsJavaScript
        configuration.setURLSchemeHandler(
            resourceHandler,
            forURLScheme: SVGResourceSchemeHandler.scheme
        )
        webView = OneViewSVGWebView(frame: .zero, configuration: configuration)
        canvasView = SVGCanvasView(webView: webView)
        super.init()

        canvasView.frame.size = source.sourceGeometry.size
        canvasView.layoutSubtreeIfNeeded()

        webView.navigationDelegate = self
        webView.allowsMagnification = false
        webView.underPageBackgroundColor = .clear
        canvasView.windowTargetChanged = { [weak self] isActive in
            self?.setWindowMorphing(isActive)
        }
        canvasView.viewportTransaction = viewportTransaction
        canvasView.inputSurface.assetURL = fileURL
        canvasView.inputSurface.copyToPasteboard = { [weak self] pasteboard in
            self?.copyDocument(to: pasteboard) == true
        }
    }

    func prepare() async throws {
        if isPrepared { return }
        if let terminalSessionFailure { throw terminalSessionFailure }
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

    func onSessionFailure(_ handler: @escaping SessionFailureHandler) {
        sessionFailureHandler = handler
        if let terminalSessionFailure {
            handler(terminalSessionFailure)
        }
    }

    func move(to url: URL) {
        fileURL = url.standardizedFileURL
        canvasView.inputSurface.assetURL = fileURL
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        preparationTask?.cancel()
        preparationTask = nil
        recoveryTask?.cancel()
        recoveryTask = nil
        viewportRecoveryRevision &+= 1
        viewportRecoveryTask?.cancel()
        viewportRecoveryTask = nil
        navigationGate?.cancel()
        navigationGate = nil
        viewportTransaction.invalidate()
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    func runtimeState() async throws -> RuntimeState {
        let value = try await frameProbe.evaluateJavaScript(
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
            """,
            in: webView,
            timeout: readinessPolicy.firstFrameTimeout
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
        return try await frameProbe.evaluateJavaScript(
            "window.eval(\(expressionJSON))",
            in: webView,
            timeout: readinessPolicy.firstFrameTimeout
        )
    }

    struct RuntimeState: Equatable {
        let ready: Bool
        let hasAnimation: Bool
    }
}

private extension SVGPresentationController {
    private func loadUntilFirstFrame() async throws {
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "PrepareSurface",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("PrepareSurface", interval) }

        try Task.checkCancellation()
        guard !isInvalidated else { throw CancellationError() }
        let networkIsolationRule = try await SVGWebIsolation.networkBlockRule(
            frameProbe: frameProbe,
            timeout: readinessPolicy.navigationTimeout
        )
        webView.configuration.userContentController.removeAllContentRuleLists()
        webView.configuration.userContentController.add(networkIsolationRule)
        guard let navigation = webView.load(URLRequest(url: resourceHandler.presentationURL)) else {
            throw PresentationPreparationError.renderingFailed
        }
        try await waitForNavigation(navigation)
        try Task.checkCancellation()
        let state = try await runtimeState()
        guard state.ready else { throw PresentationPreparationError.renderingFailed }
        hasAnimation = state.hasAnimation
        if !hasAnimation { isPlaying = false }
        _ = try await frameProbe.evaluateJavaScript(
            playbackStateScript,
            in: webView,
            timeout: readinessPolicy.firstFrameTimeout
        )
        _ = try await frameProbe.evaluateJavaScript(
            morphStateScript,
            in: webView,
            timeout: readinessPolicy.firstFrameTimeout
        )
        try await prepareFirstCompositorFrame()
        isPrepared = true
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
        _ = try await frameProbe.snapshot(
            of: webView,
            configuration: configuration,
            timeout: readinessPolicy.firstFrameTimeout
        )
    }

    private func beginViewportRecovery(at magnification: CGFloat) {
        guard !isInvalidated, terminalSessionFailure == nil else { return }
        viewportRecoveryRevision &+= 1
        let revision = viewportRecoveryRevision
        viewportRecoveryTask?.cancel()
        viewportRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                isPrepared = false
                try await loadUntilFirstFrame()
                try Task.checkCancellation()
                guard viewportRecoveryRevision == revision, !isInvalidated else { return }
                canvasView.layoutSubtreeIfNeeded()
                let center = CGPoint(
                    x: canvasView.bounds.midX,
                    y: canvasView.bounds.midY
                )
                try await viewportTransaction.completeRecovery(
                    at: magnification,
                    centeredAt: center
                )
            } catch {
                guard viewportRecoveryRevision == revision,
                      !Task.isCancelled,
                      !isInvalidated
                else { return }
                reportTerminalSessionFailure(error)
            }
            if viewportRecoveryRevision == revision {
                viewportRecoveryTask = nil
            }
        }
    }

    private func reportTerminalSessionFailure(_ error: Error) {
        guard terminalSessionFailure == nil else { return }
        terminalSessionFailure = error
        isPrepared = false
        viewportRecoveryRevision &+= 1
        preparationTask?.cancel()
        preparationTask = nil
        recoveryTask?.cancel()
        recoveryTask = nil
        viewportRecoveryTask?.cancel()
        viewportRecoveryTask = nil
        // A terminal session outcome retires the compositor transaction it
        // owns. Leaving its bitmap cover mounted would create a third,
        // ownerless presentation after ViewerModel publishes the failure.
        viewportTransaction.invalidate()
        webView.stopLoading()
        sessionFailureHandler?(error)
    }

    private func waitForNavigation(_ navigation: WKNavigation) async throws {
        let gate = SVGNavigationGate(navigation: navigation)
        navigationGate = gate
        defer {
            if navigationGate === gate { navigationGate = nil }
        }
        try await withTaskCancellationHandler {
            try await gate.value(timeout: readinessPolicy.navigationTimeout)
        } onCancel: {
            Task { @MainActor [weak self, weak gate] in
                gate?.cancel()
                self?.webView.stopLoading()
            }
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
        let wroteURL = pasteboard.writeObjects([fileURL as NSURL])
        let svgType = NSPasteboard.PasteboardType(UTType.svg.identifier)
        let wroteSVG = pasteboard.setData(source.sourceData, forType: svgType)
        if let sourceText = String(data: source.sourceData, encoding: .utf8) {
            pasteboard.setString(sourceText, forType: .string)
        }
        return wroteURL || wroteSVG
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
        preferences.allowsContentJavaScript = scriptPolicy.allowsJavaScript
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel, preferences)
            return
        }

        let allowed = navigationAction.targetFrame?.isMainFrame != false
            && resourceHandler.isPresentationURL(url)
        decisionHandler(allowed ? .allow : .cancel, preferences)
    }

    func webView(_: WKWebView, didFinish navigation: WKNavigation!) {
        guard let navigation else { return }
        navigationGate?.resolveSuccess(for: navigation)
    }

    func webView(_: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard let navigation else { return }
        navigationGate?.resolveFailure(error, for: navigation)
    }

    func webView(
        _: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        guard let navigation else { return }
        navigationGate?.resolveFailure(error, for: navigation)
    }

    func webViewWebContentProcessDidTerminate(_: WKWebView) {
        navigationGate?.fail(PresentationPreparationError.renderingFailed)
        guard isPrepared, !isInvalidated else { return }
        isPrepared = false
        preparationTask = nil
        viewportRecoveryRevision &+= 1
        let revision = viewportRecoveryRevision
        let recoveryMagnification = viewportTransaction.hasRecoveryCover
            ? viewportTransaction.layoutMagnification
            : nil
        viewportRecoveryTask?.cancel()
        viewportRecoveryTask = nil
        recoveryTask?.cancel()
        recoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if viewportRecoveryRevision == revision {
                    recoveryTask = nil
                }
            }
            do {
                try await prepare()
                try Task.checkCancellation()
                guard viewportRecoveryRevision == revision, !isInvalidated else {
                    return
                }
                if let recoveryMagnification {
                    canvasView.layoutSubtreeIfNeeded()
                    try await viewportTransaction.completeRecovery(
                        at: recoveryMagnification,
                        centeredAt: CGPoint(
                            x: canvasView.bounds.midX,
                            y: canvasView.bounds.midY
                        )
                    )
                }
            } catch {
                guard viewportRecoveryRevision == revision,
                      !Task.isCancelled,
                      !isInvalidated
                else { return }
                reportTerminalSessionFailure(error)
            }
        }
    }
}

@MainActor
private final class SVGNavigationGate {
    private weak var navigation: WKNavigation?
    private var continuation: CheckedContinuation<Void, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var terminalResult: Result<Void, Error>?

    init(navigation: WKNavigation) {
        self.navigation = navigation
    }

    func value(timeout: Duration) async throws {
        try await withCheckedThrowingContinuation { continuation in
            if let terminalResult {
                continuation.resume(with: terminalResult)
                return
            }
            self.continuation = continuation
            timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: max(timeout, .zero))
                guard !Task.isCancelled else { return }
                self?.fail(PresentationPreparationError.timedOut)
            }
        }
    }

    func resolveSuccess(for navigation: WKNavigation) {
        guard self.navigation === navigation else { return }
        resolve(.success(()))
    }

    func resolveFailure(_ error: Error, for navigation: WKNavigation) {
        guard self.navigation === navigation else { return }
        if (error as? URLError)?.code == .cancelled {
            cancel()
        } else {
            fail(error)
        }
    }

    func fail(_ error: Error) {
        resolve(.failure(error))
    }

    func cancel() {
        resolve(.failure(CancellationError()))
    }

    private func resolve(_ result: Result<Void, Error>) {
        guard terminalResult == nil else { return }
        terminalResult = result
        timeoutTask?.cancel()
        timeoutTask = nil
        continuation?.resume(with: result)
        continuation = nil
    }
}

@MainActor
private enum SVGWebIsolation {
    private static var cachedRule: WKContentRuleList?

    static func networkBlockRule(
        frameProbe: WebKitFrameProbe,
        timeout: Duration
    ) async throws -> WKContentRuleList {
        if let cachedRule { return cachedRule }
        let rule = try await compileNetworkBlockRule(
            frameProbe: frameProbe,
            timeout: timeout
        )
        cachedRule = rule
        return rule
    }

    private static func compileNetworkBlockRule(
        frameProbe: WebKitFrameProbe,
        timeout: Duration
    ) async throws -> WKContentRuleList {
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
        return try await frameProbe.compileContentRuleList(
            identifier: "com.oneview.viewer.svg-network-isolation-v1",
            source: source,
            timeout: timeout
        )
    }
}
