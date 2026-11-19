import AppKit
import Foundation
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
    let resourceHandler: SVGResourceSchemeHandler
    private let webEnvironment: SVGWebEnvironment
    let scriptPolicy: SVGScriptPolicy
    private let frameProbe: WebKitFrameProbe
    private let readinessPolicy: SVGReadinessPolicy
    private let readinessClock: PresentationReadinessClock
    private let runtimeBridge: SVGRuntimeBridge
    private var preparationTask: Task<Void, Error>?
    private var recoveryTask: Task<Void, Never>?
    private var viewportRecoveryTask: Task<Void, Never>?
    private var viewportRecoveryRevision: UInt64 = 0
    private var sessionFailureHandler: SessionFailureHandler?
    private var terminalSessionFailure: Error?
    private(set) var navigationReceipt: WebKitFrameProbe.NavigationReceipt?
    private let openingImageCache: SVGOpeningImageCache
    private let openingCacheKey: String?
    private var isPrepared = false
    private var hasMounted = false
    private var refinementTask: Task<Void, Never>?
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
        webEnvironment: SVGWebEnvironment = SVGWebEnvironment(),
        frameProbe: WebKitFrameProbe = WebKitFrameProbe(),
        readinessPolicy: SVGReadinessPolicy = .production,
        readinessClock: PresentationReadinessClock = .continuous,
        openingImage: CGImage? = nil,
        openingImageCache: SVGOpeningImageCache = .shared
    ) {
        self.source = source
        self.openingImageCache = openingImageCache
        openingCacheKey = source.usesOpeningImage && openingImage == nil ? SVGOpeningImage.cacheKey(for: source) : nil
        fileURL = source.sourceURL
        self.scriptPolicy = scriptPolicy
        self.webEnvironment = webEnvironment
        self.frameProbe = frameProbe
        self.readinessPolicy = readinessPolicy
        self.readinessClock = readinessClock
        isPlaying = autoplay && openingImage == nil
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
            source: source,
            hasCachedOpeningImage: openingImage != nil
        )
        canvasView = SVGCanvasView(webView: webView)
        super.init()
        if source.usesOpeningImage { canvasView.staticDrawing.resourceHandler = resourceHandler }
        if let openingImage { canvasView.showOpeningImage(openingImage) }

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
            self?.copyContent(to: pasteboard) == true
        }
    }

    func prepare() async throws {
        guard !isInvalidated else { throw CancellationError() }
        if canvasView.showsOpeningImage { return }
        try await prepareLiveDocument()
    }

    private func prepareLiveDocument() async throws {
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
        defer { preparationTask = nil }
        try await task.value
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

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        refinementTask?.cancel()
        refinementTask = nil
        canvasView.staticDrawing.invalidate(in: canvasView)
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
        webEnvironment.retire(resourceHandler)
    }

    func revealFullDetail() {
        hasMounted = true
        guard source.usesOpeningImage, !isInvalidated else { return }
        canvasView.trackFittedDrawingScale()
        if canvasView.showsOpeningImage {
            guard refinementTask == nil else { return }
            refinementTask = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await prepareLiveDocument()
                } catch {
                    if !isInvalidated, !Task.isCancelled { reportTerminalSessionFailure(error) }
                }
                refinementTask = nil
            }
        } else if isPrepared {
            cacheOpeningImage()
        }
    }

    func runtimeState() async throws -> SVGRuntimeState {
        if canvasView.showsOpeningImage { try await prepareLiveDocument() }
        return try await runtimeBridge.state(
            deadline: readinessPolicy.firstFrameDeadline(using: readinessClock)
        )
    }

    func evaluateInSVGDocument(_ expression: String) async throws -> Any? {
        if canvasView.showsOpeningImage { try await prepareLiveDocument() }
        return try await runtimeBridge.evaluateInDocument(
            expression, timeout: readinessPolicy.firstFrameTimeout,
            drawingChanged: canvasView.staticDrawing.presentsZoom ? { [canvasView] in
                canvasView.staticDrawing.refresh(in: canvasView)
            } : nil
        )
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
        let stagedBounds = webView.bounds
        let stagedScale = webView.magnification
        let stagedRevision = canvasView.viewportRevision
        guard let navigation = webView.load(URLRequest(url: resourceHandler.presentationURL)) else {
            throw PresentationPreparationError.renderingFailed
        }
        try await waitForNavigation(navigation, deadline: navigationDeadline)
        try navigationDeadline.check()
        try Task.checkCancellation()
        let firstFrameDeadline = readinessPolicy.firstFrameDeadline(using: readinessClock)
        let state = try await runtimeBridge.initialState(
            deadline: firstFrameDeadline,
            restoringAuthoredDrawing: canvasView.requiresAuthoredVector && !canvasView.staticDrawing.presentsZoom
        )
        guard state.ready else { throw PresentationPreparationError.renderingFailed }
        hasAnimation = state.hasAnimation
        hasInteractiveDocument = state.hasInteraction
        canvasView.setDocumentInteraction(state.hasInteraction)
        if !hasAnimation { isPlaying = false }
        try await runtimeBridge.synchronizeInitialState(
            hasAnimation: hasAnimation,
            isPlaying: isPlaying,
            isWindowMorphing: isWindowMorphing,
            deadline: firstFrameDeadline
        )
        let alreadyPainted = state.hasLoadedContentPaint && !hasAnimation && !hasInteractiveDocument
            && !source.hasAuthoredScript && !isWindowMorphing && webView.bounds == stagedBounds
            && stagedScale == 1 && webView.magnification == 1
        try await confirmOpeningFrame(
            stagedRevision: stagedRevision, deadline: firstFrameDeadline, alreadyPainted: alreadyPainted
        )
        isPrepared = true
        if hasMounted { cacheOpeningImage() }
    }

    private func confirmOpeningFrame(
        stagedRevision: UInt64, deadline firstFrameDeadline: PresentationReadinessDeadline, alreadyPainted: Bool
    ) async throws {
        try await canvasView.revealCurrentOpeningFrame { revision in
            if canvasView.staticDrawing.presentsZoom { return }
            let deadline = revision == stagedRevision
                ? firstFrameDeadline
                : readinessPolicy.firstFrameDeadline(using: readinessClock)
            let needsPreview = openingCacheKey != nil && !canvasView.staticDrawing.hasPreview
            try await runtimeBridge.prepareFirstCompositorFrame(
                deadline: deadline, alreadyPainted: alreadyPainted && revision == stagedRevision,
                didPaint: needsPreview ? { image in
                    if revision == self.canvasView.viewportRevision { self.canvasView.staticDrawing.remember(image) }
                } : nil
            )
        }
    }

    private func cacheOpeningImage() {
        guard let openingCacheKey else { return }
        SVGOpeningImage.revealAndCache(
            in: webView, key: openingCacheKey, cache: openingImageCache
        ) { [weak self] image in
            guard let self, !isInvalidated else { return }
            canvasView.staticDrawing.remember(image)
        }
    }

    private func setWindowMorphing(_ isActive: Bool) {
        guard isWindowMorphing != isActive else { return }
        isWindowMorphing = isActive
        applyMorphState()
    }

    private func beginViewportRecovery(at magnification: CGFloat) {
        guard !isInvalidated, terminalSessionFailure == nil else { return }
        viewportRecoveryRevision &+= 1
        let revision = viewportRecoveryRevision
        viewportRecoveryTask?.cancel()
        viewportRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if canvasView.showsOpeningImage {
                    try await prepareLiveDocument()
                } else {
                    isPrepared = false
                    try await loadUntilFirstFrame()
                }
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
        guard isPrepared, !isInvalidated else { return }
        runtimeBridge.applyPlayback(isPlaying: isPlaying)
    }

    private func applyMorphState() {
        guard isPrepared, !isInvalidated else { return }
        runtimeBridge.applyMorph(isWindowMorphing: isWindowMorphing)
    }
}

package extension SVGPresentationController {
    func webViewWebContentProcessDidTerminate(_: WKWebView) {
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
