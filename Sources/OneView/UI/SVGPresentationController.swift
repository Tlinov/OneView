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
    private let webEnvironment: SVGWebEnvironment
    private let scriptPolicy: SVGScriptPolicy
    private let frameProbe: WebKitFrameProbe
    private let readinessPolicy: SVGReadinessPolicy
    private let readinessClock: PresentationReadinessClock
    private let runtimeBridge: SVGRuntimeBridge
    private var preparationTask: Task<Void, Error>?
    private var recoveryTask: Task<Void, Never>?
    private var recoveryRevision: UInt64 = 0
    private var sessionFailureHandler: SessionFailureHandler?
    private var terminalSessionFailure: Error?
    private var navigationReceipt: WebKitFrameProbe.NavigationReceipt?
    private var isPrepared = false
    private var isInvalidated = false
    private lazy var viewportController = SVGViewportController(
        webView: webView
    )

    init(
        source: SVGPreparedSource,
        autoplay: Bool,
        scriptPolicy: SVGScriptPolicy = .isolated,
        webEnvironment: SVGWebEnvironment = SVGWebEnvironment(),
        frameProbe: WebKitFrameProbe = WebKitFrameProbe(),
        readinessPolicy: SVGReadinessPolicy = .production,
        readinessClock: PresentationReadinessClock = .continuous
    ) {
        self.source = source
        fileURL = source.sourceURL
        self.scriptPolicy = scriptPolicy
        self.webEnvironment = webEnvironment
        self.frameProbe = frameProbe
        self.readinessPolicy = readinessPolicy
        self.readinessClock = readinessClock
        isPlaying = autoplay
        hasAnimation = false
        hasInteractiveDocument = false
        let resourceHandler = SVGResourceSchemeHandler(source: source)
        self.resourceHandler = resourceHandler
        let webView = webEnvironment.makeWebView(
            frame: .zero,
            resourceHandler: resourceHandler,
            scriptPolicy: scriptPolicy
        )
        self.webView = webView
        runtimeBridge = SVGRuntimeBridge(
            webView: webView,
            frameProbe: frameProbe,
            scriptPolicy: scriptPolicy,
            source: source
        )
        canvasView = SVGCanvasView(webView: webView)
        super.init()

        canvasView.frame.size = source.sourceGeometry.size
        canvasView.layoutSubtreeIfNeeded()

        webView.navigationDelegate = self
        webView.allowsMagnification = false
        webView.underPageBackgroundColor = .clear
        canvasView.viewportController = viewportController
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
            try await loadUntilReady()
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
        recoveryRevision &+= 1
        navigationReceipt?.cancel()
        navigationReceipt = nil
        viewportController.invalidate()
        canvasView.invalidateInteractionRouting()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webEnvironment.retire(resourceHandler)
    }

    func runtimeState() async throws -> SVGRuntimeState {
        try await runtimeBridge.state(
            deadline: readinessPolicy.documentReadyDeadline(using: readinessClock)
        )
    }

    package func evaluateInSVGDocument(_ expression: String) async throws -> Any? {
        try await runtimeBridge.evaluateInDocument(
            expression,
            timeout: readinessPolicy.documentReadyTimeout
        )
    }
}

private extension SVGPresentationController {
    private func loadUntilReady() async throws {
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "PrepareSurface",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("PrepareSurface", interval) }

        try Task.checkCancellation()
        guard !isInvalidated else { throw CancellationError() }
        await webEnvironment.prepareForUse()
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
        let documentReadyDeadline = readinessPolicy.documentReadyDeadline(using: readinessClock)
        let state = try await runtimeBridge.state(deadline: documentReadyDeadline)
        guard state.ready else { throw PresentationPreparationError.renderingFailed }
        hasAnimation = state.hasAnimation
        hasInteractiveDocument = state.hasInteraction
        canvasView.setDocumentInteraction(state.hasInteraction)
        if !hasAnimation { isPlaying = false }
        try await runtimeBridge.synchronizeInitialState(
            hasAnimation: hasAnimation,
            isPlaying: isPlaying,
            deadline: documentReadyDeadline
        )
        viewportController.presentationDidBecomeReady()
        isPrepared = true
    }

    private func reportTerminalSessionFailure(_ error: Error) {
        guard terminalSessionFailure == nil else { return }
        terminalSessionFailure = error
        isPrepared = false
        recoveryRevision &+= 1
        preparationTask?.cancel()
        preparationTask = nil
        recoveryTask?.cancel()
        recoveryTask = nil
        viewportController.invalidate()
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
        guard isPrepared, !isInvalidated else { return }
        runtimeBridge.applyPlayback(isPlaying: isPlaying)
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

        let isMainFrame = navigationAction.targetFrame?.isMainFrame != false
        let allowed = (isMainFrame && resourceHandler.isPresentationURL(url))
            || (!isMainFrame && resourceHandler.isSourceDocumentURL(url))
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
        recoveryRevision &+= 1
        let revision = recoveryRevision
        viewportController.beginExternalRecovery()
        recoveryTask?.cancel()
        recoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if recoveryRevision == revision {
                    recoveryTask = nil
                }
            }
            do {
                try await prepare()
                try Task.checkCancellation()
                guard recoveryRevision == revision, !isInvalidated else {
                    return
                }
            } catch {
                guard recoveryRevision == revision,
                      !Task.isCancelled,
                      !isInvalidated
                else { return }
                reportTerminalSessionFailure(error)
            }
        }
    }
}
