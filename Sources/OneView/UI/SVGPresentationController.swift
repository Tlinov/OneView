import AppKit
import Foundation
import UniformTypeIdentifiers
@preconcurrency import WebKit

@MainActor
package final class SVGPresentationController: NSObject, ObservableObject {
    typealias SessionFailureHandler = @MainActor (Error) -> Void

    package let source: SVGPreparedSource
    @Published private(set) var fileURL: URL
    @Published package private(set) var isPlaying: Bool
    @Published private(set) var hasAnimation: Bool
    @Published private(set) var hasInteractiveDocument: Bool

    let canvasView: SVGCanvasView

    private let webView: WKWebView
    private let resourceHandler: SVGResourceSchemeHandler
    private let scriptPolicy: SVGScriptPolicy
    private let frameProbe: WebKitFrameProbe
    private let readinessPolicy: SVGReadinessPolicy
    private let readinessClock: PresentationReadinessClock
    private var preparationTask: Task<Void, Error>?
    private var recoveryTask: Task<Void, Never>?
    private var viewportRecoveryTask: Task<Void, Never>?
    private var viewportRecoveryRevision: UInt64 = 0
    private var sessionFailureHandler: SessionFailureHandler?
    private var terminalSessionFailure: Error?
    private var navigationReceipt: WebKitFrameProbe.NavigationReceipt?
    private var isPrepared = false
    private var isInvalidated = false
    private var isWindowMorphing = false
    private lazy var viewportTransaction = SVGViewportTransaction(
        webView: webView,
        canvasView: canvasView,
        frameProbe: frameProbe,
        readinessPolicy: readinessPolicy,
        readinessClock: readinessClock,
        recoveryRequest: { [weak self] magnification in
            self?.beginViewportRecovery(at: magnification)
        }
    )

    init(
        source: SVGPreparedSource,
        autoplay: Bool,
        scriptPolicy: SVGScriptPolicy = .isolated,
        frameProbe: WebKitFrameProbe = WebKitFrameProbe(),
        readinessPolicy: SVGReadinessPolicy = .production,
        readinessClock: PresentationReadinessClock = .continuous
    ) {
        self.source = source
        fileURL = source.sourceURL
        self.scriptPolicy = scriptPolicy
        self.frameProbe = frameProbe
        self.readinessPolicy = readinessPolicy
        self.readinessClock = readinessClock
        isPlaying = autoplay
        hasAnimation = false
        hasInteractiveDocument = false
        let resourceHandler = SVGResourceSchemeHandler(source: source)
        self.resourceHandler = resourceHandler
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = scriptPolicy.allowsJavaScript
        configuration.setURLSchemeHandler(
            resourceHandler,
            forURLScheme: SVGResourceSchemeHandler.scheme
        )
        webView = WKWebView(frame: .zero, configuration: configuration)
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

    package func togglePlayback() {
        guard hasAnimation else { return }
        isPlaying.toggle()
        applyPlaybackState()
    }

    package func pause() {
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

    package func move(to url: URL) {
        fileURL = url.standardizedFileURL
        canvasView.inputSurface.assetURL = fileURL
    }

    @discardableResult
    package func copyContent(to pasteboard: NSPasteboard = .general) -> Bool {
        copyDocument(to: pasteboard)
    }

    package func ownsFocusedResponder(in window: NSWindow) -> Bool {
        guard canvasView.window === window,
              let responder = window.firstResponder as? NSView
        else { return false }
        return responder === canvasView || responder.isDescendant(of: canvasView)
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
        navigationReceipt?.cancel()
        navigationReceipt = nil
        viewportTransaction.invalidate()
        canvasView.invalidateInteractionRouting()
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    func runtimeState() async throws -> RuntimeState {
        try await runtimeState(
            deadline: readinessPolicy.firstFrameDeadline(using: readinessClock)
        )
    }

    private func runtimeState(
        deadline: PresentationReadinessDeadline
    ) async throws -> RuntimeState {
        let authoredScript = scriptPolicy.allowsJavaScript && source.hasAuthoredScript
        let authoredHandlersAllowed = scriptPolicy.allowsJavaScript
        let value = try await frameProbe.evaluateJavaScript(
            """
            (() => {
              const root = document.documentElement;
              if (document.readyState !== 'complete'
                  || !root
                  || root.localName?.toLowerCase() !== 'svg') {
                return { ready: false, hasAnimation: false, hasInteraction: false };
              }
              const smil = document.querySelector('animate, animateMotion, animateTransform, set');
              const animations = document.getAnimations ? document.getAnimations() : [];
              const authoredLink = document.querySelector('[tabindex], foreignObject')
                || Array.from(document.querySelectorAll('a')).some(link =>
                  link.hasAttribute('href')
                  || link.hasAttributeNS('http://www.w3.org/1999/xlink', 'href')
                );
              const authoredScript = \(authoredScript ? "true" : "false");
              const authoredHandler = \(authoredHandlersAllowed ? "true" : "false")
                && Array.from(document.querySelectorAll('*')).some(element =>
                  Array.from(element.attributes || []).some(attribute =>
                    attribute.name.toLowerCase().startsWith('on')
                  )
                );
              const interactiveStyle = Array.from(document.styleSheets || []).some(sheet => {
                try {
                  const visitsPointerState = rules => Array.from(rules || []).some(rule =>
                    String(rule.selectorText || '').includes(':hover')
                    || String(rule.selectorText || '').includes(':active')
                    || visitsPointerState(rule.cssRules)
                  );
                  return visitsPointerState(sheet.cssRules);
                } catch (_) {
                  return false;
                }
              });
              return {
                ready: true,
                hasAnimation: Boolean(smil || animations.length),
                hasInteraction: Boolean(
                  authoredLink || authoredScript || authoredHandler || interactiveStyle
                )
              };
            })()
            """,
            in: webView,
            timeout: deadline.remaining()
        )
        try deadline.check()
        guard let payload = value as? [String: Any] else {
            return RuntimeState(ready: false, hasAnimation: false, hasInteraction: false)
        }
        return RuntimeState(
            ready: payload["ready"] as? Bool ?? false,
            hasAnimation: payload["hasAnimation"] as? Bool ?? false,
            hasInteraction: payload["hasInteraction"] as? Bool ?? false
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
        let hasInteraction: Bool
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
        let navigationDeadline = readinessPolicy.navigationDeadline(using: readinessClock)
        let networkIsolationRule = try await SVGWebIsolation.networkBlockRule(
            frameProbe: frameProbe,
            deadline: navigationDeadline
        )
        webView.configuration.userContentController.removeAllContentRuleLists()
        webView.configuration.userContentController.add(networkIsolationRule)
        try navigationDeadline.check()
        guard let navigation = webView.load(URLRequest(url: resourceHandler.presentationURL)) else {
            throw PresentationPreparationError.renderingFailed
        }
        try await waitForNavigation(navigation, deadline: navigationDeadline)
        try navigationDeadline.check()
        try Task.checkCancellation()
        let firstFrameDeadline = readinessPolicy.firstFrameDeadline(using: readinessClock)
        let state = try await runtimeState(deadline: firstFrameDeadline)
        guard state.ready else { throw PresentationPreparationError.renderingFailed }
        hasAnimation = state.hasAnimation
        hasInteractiveDocument = state.hasInteraction
        canvasView.setDocumentInteraction(state.hasInteraction)
        if !hasAnimation { isPlaying = false }
        _ = try await frameProbe.evaluateJavaScript(
            playbackStateScript,
            in: webView,
            timeout: firstFrameDeadline.remaining()
        )
        try firstFrameDeadline.check()
        _ = try await frameProbe.evaluateJavaScript(
            morphStateScript,
            in: webView,
            timeout: firstFrameDeadline.remaining()
        )
        try firstFrameDeadline.check()
        try await prepareFirstCompositorFrame(deadline: firstFrameDeadline)
        isPrepared = true
    }

    private func setWindowMorphing(_ isActive: Bool) {
        guard isWindowMorphing != isActive else { return }
        isWindowMorphing = isActive
        applyMorphState()
    }

    private func prepareFirstCompositorFrame(
        deadline: PresentationReadinessDeadline
    ) async throws {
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
            timeout: deadline.remaining()
        )
        try deadline.check()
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

    private func waitForNavigation(
        _ navigation: WKNavigation,
        deadline: PresentationReadinessDeadline
    ) async throws {
        let receipt = frameProbe.navigationReceipt(for: navigation)
        navigationReceipt = receipt
        defer {
            if navigationReceipt === receipt { navigationReceipt = nil }
        }
        try await withTaskCancellationHandler {
            try await frameProbe.waitForNavigation(
                receipt,
                timeout: deadline.remaining()
            )
        } onCancel: {
            Task { @MainActor [weak self] in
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
    package func webView(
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

    package func webView(_: WKWebView, didFinish navigation: WKNavigation!) {
        guard let navigation else { return }
        navigationReceipt?.resolveSuccess(for: navigation)
    }

    package func webView(_: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard let navigation else { return }
        navigationReceipt?.resolveFailure(error, for: navigation)
    }

    package func webView(
        _: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        guard let navigation else { return }
        navigationReceipt?.resolveFailure(error, for: navigation)
    }

    package func webViewWebContentProcessDidTerminate(_: WKWebView) {
        navigationReceipt?.failForWebContentTermination()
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
private enum SVGWebIsolation {
    private static var cachedRule: WKContentRuleList?

    static func networkBlockRule(
        frameProbe: WebKitFrameProbe,
        deadline: PresentationReadinessDeadline
    ) async throws -> WKContentRuleList {
        if let cachedRule {
            try deadline.check()
            return cachedRule
        }
        let rule = try await compileNetworkBlockRule(
            frameProbe: frameProbe,
            deadline: deadline
        )
        try deadline.check()
        cachedRule = rule
        return rule
    }

    private static func compileNetworkBlockRule(
        frameProbe: WebKitFrameProbe,
        deadline: PresentationReadinessDeadline
    ) async throws -> WKContentRuleList {
        let source = """
        [
          { "trigger": { "url-filter": "^http" }, "action": { "type": "block" } },
          { "trigger": { "url-filter": "^ws" }, "action": { "type": "block" } },
          { "trigger": { "url-filter": "^ftp" }, "action": { "type": "block" } }
        ]
        """
        return try await frameProbe.compileContentRuleList(
            identifier: "com.oneview.viewer.svg-network-isolation-v1",
            source: source,
            timeout: deadline.remaining()
        )
    }
}
