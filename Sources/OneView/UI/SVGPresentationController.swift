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
    private var preparationTask: SharedPresentationWork<Void>?
    private var recoveryTask: Task<Void, Never>?
    private var recoveryRevision: UInt64 = 0
    private var sessionFailureHandler: SessionFailureHandler?
    private var terminalSessionFailure: Error?
    private(set) var navigationReceipt: WebKitFrameProbe.NavigationReceipt?
    private let openingImageCache: SVGOpeningImageCache
    private let openingCacheKey: String?
    private var isPrepared = false
    private var hasMounted = false
    private var refinementTask: Task<Void, Never>?
    private var isInvalidated = false
    private var allowsViewReuse: Bool

    init(
        source: SVGPreparedSource,
        autoplay: Bool,
        scriptPolicy: SVGScriptPolicy = .isolated,
        webEnvironment: SVGWebEnvironment = SVGWebEnvironment(lookahead: nil),
        frameProbe: WebKitFrameProbe = WebKitFrameProbe(),
        readinessPolicy: SVGReadinessPolicy = .production,
        readinessClock: PresentationReadinessClock = .continuous,
        openingImage: CGImage? = nil,
        openingImageCache: SVGOpeningImageCache = .shared
    ) {
        self.source = source
        allowsViewReuse = source.canReuseWebView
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
            frame: .zero, resourceHandler: resourceHandler,
            scriptPolicy: scriptPolicy, forDrawing: source.canReuseWebView
        )
        self.webView = webView
        runtimeBridge = SVGRuntimeBridge(
            webView: webView,
            frameProbe: frameProbe,
            scriptPolicy: scriptPolicy,
            source: source,
            hasCachedOpeningImage: openingImage != nil
        )
        canvasView = SVGCanvasView(webView: webView, frameProbe: frameProbe, policy: readinessPolicy)
        super.init()
        canvasView.authoredDrawingFailed = { [weak self] error in self?.reportTerminalSessionFailure(error) }
        if source.usesOpeningImage { canvasView.staticDrawing.resourceHandler = resourceHandler }
        if let openingImage { canvasView.showOpeningImage(openingImage) }

        canvasView.confirmWindowFrame = { [weak self] request in
            guard let self, !isInvalidated else { throw CancellationError() }
            try Task.checkCancellation()
            if canvasView.showsOpeningImage {
                let revision = canvasView.viewportRevision
                try await prepareLiveDocument()
                try Task.checkCancellation()
                // Opening confirmed the entire canvas, including the requested window region.
                guard revision == canvasView.viewportRevision,
                      dimensionsMatch(canvasView.nativeSurfaceGeometry.visibleFrame.size, request.rendererSize)
                else { throw CancellationError() }
                return
            }
            try await proveWindowFrame(request, deadline: readinessPolicy.documentReadyDeadline(using: readinessClock))
        }

        canvasView.frame.size = source.sourceGeometry.size
        canvasView.layoutSubtreeIfNeeded()

        webView.navigationDelegate = self
        webView.allowsMagnification = false
        webView.underPageBackgroundColor = .clear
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
        try Task.checkCancellation()
        if let preparationTask {
            try await preparationTask.value()
            return
        }
        let task = SharedPresentationWork { [weak self] in
            guard let self else { throw CancellationError() }
            try await loadUntilReady()
        }
        preparationTask = task
        defer { if preparationTask === task { preparationTask = nil } }
        try await task.value()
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
        recoveryRevision &+= 1
        navigationReceipt?.cancel()
        navigationReceipt = nil
        canvasView.confirmWindowFrame = nil
        canvasView.invalidateInteractionRouting()
        webView.stopLoading()
        webView.navigationDelegate = nil
        let reusable = allowsViewReuse && isPrepared && !hasAnimation && !hasInteractiveDocument
        webEnvironment.retire(resourceHandler, drawing: reusable ? self : nil)
    }

    func revealFullDetail() {
        guard !isInvalidated else { return }
        hasMounted = true
        if allowsViewReuse { webEnvironment.drawingDidMount(in: webView, scriptPolicy: scriptPolicy) }
        guard source.usesOpeningImage else { return }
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
        guard !isInvalidated else { throw CancellationError() }
        if canvasView.showsOpeningImage || source.canReuseWebView { try await prepareLiveDocument() }
        return try await runtimeBridge.state(
            deadline: readinessPolicy.documentReadyDeadline(using: readinessClock)
        )
    }

    /// Sets the one canvas/page-scale pair before WebKit starts loading. The
    /// same pair is reused when SwiftUI accepts the prepared surface, so the
    /// first remote layer tree already has the shape the window will reveal.
    @discardableResult
    package func stageInitialViewport(_ viewport: CGSize, backingScale: CGFloat) -> CGSize {
        guard !isPrepared, !isInvalidated,
              viewport.width > 0, viewport.height > 0
        else { return canvasView.bounds.size }
        let sourceSize = source.sourceGeometry.naturalPointSize(backingScale: backingScale)
        let magnification = ImageDisplayGeometry.coveringMagnification(imageSize: sourceSize, viewport: viewport)
        canvasView.frame.size = CGSize(
            width: sourceSize.width * magnification,
            height: sourceSize.height * magnification
        )
        canvasView.layoutSubtreeIfNeeded()
        canvasView.imageCanvasSetMagnification(magnification, centeredAt: .zero)
        return canvasView.bounds.size
    }

    package func evaluateInSVGDocument(_ expression: String) async throws -> Any? {
        guard !isInvalidated else { throw CancellationError() }
        allowsViewReuse = false
        try await prepareLiveDocument()
        guard !isInvalidated else { throw CancellationError() }
        return try await runtimeBridge.evaluateInDocument(
            expression, timeout: readinessPolicy.documentReadyTimeout,
            drawingChanged: canvasView.staticDrawing.presentsZoom ? { [canvasView] in
                canvasView.staticDrawing.refresh(in: canvasView)
            } : nil
        )
    }
}

private extension SVGPresentationController {
    private func loadUntilReady() async throws {
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval("PrepareSurface", id: signposter.makeSignpostID())
        defer { signposter.endInterval("PrepareSurface", interval) }

        try Task.checkCancellation()
        guard !isInvalidated else { throw CancellationError() }
        await webEnvironment.prepareForUse()
        try Task.checkCancellation()
        guard !isInvalidated else { throw CancellationError() }
        let navigationDeadline = readinessPolicy.navigationDeadline(using: readinessClock)
        let isolation = try await SVGWebIsolation.prepare(frameProbe: frameProbe, deadline: navigationDeadline)
        try navigationDeadline.check()
        try Task.checkCancellation()
        guard !isInvalidated, webEnvironment.containsRoute(for: resourceHandler) else {
            throw CancellationError()
        }
        let stagedSize = webView.bounds.size
        let stagedScale = webView.magnification
        let stagedRevision = canvasView.viewportRevision
        try await isolation.loadDocument(self) {
            try await waitForNavigation($0, deadline: navigationDeadline)
        }
        try navigationDeadline.check()
        try Task.checkCancellation()
        // Main-frame navigation may reset page scale. Restore the staged value
        // before runtime inspection so both authored layout and the first
        // accepted paint are produced for the final logical viewport.
        let preservedViewport = stagedSize == webView.bounds.size
            && stagedScale == 1 && canvasView.intendedMagnification == 1 && webView.magnification == 1
        if !preservedViewport { canvasView.reapplyIntendedMagnification() }
        let documentReadyDeadline = readinessPolicy.documentReadyDeadline(using: readinessClock)
        let state = try await runtimeBridge.initialState(
            deadline: documentReadyDeadline,
            canReusePaint: preservedViewport && stagedRevision == canvasView.viewportRevision,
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
            deadline: documentReadyDeadline
        )
        let reusePaint = preservedViewport && !source.usesOpeningImage
            && !state.hasAnimation && !state.hasInteraction && !source.hasAuthoredScript
        try await canvasView.revealCurrentOpeningFrame { revision in
            // The complete native drawing already covers the window. Its refinement paints
            // the latest visible rectangle directly from this document after navigation.
            try documentReadyDeadline.check()
            if canvasView.staticDrawing.presentsZoom { return }
            let bounds = canvasView.bounds
            try await proveWindowFrame(
                ImageCanvasWindowFrameRequest(rendererSize: bounds.size, documentRect: bounds),
                deadline: documentReadyDeadline,
                paintedViewport: reusePaint && revision == stagedRevision ? state.paintedViewport : nil,
                needsZoomPreview: openingCacheKey != nil && !canvasView.staticDrawing.hasPreview
            )
        }
        guard !isInvalidated else { throw CancellationError() }
        if source.canReuseWebView, webView.alphaValue == 0 { webView.alphaValue = 1 }
        isPrepared = true
        if hasMounted { cacheOpeningImage() }
    }

    func cacheOpeningImage() {
        guard let openingCacheKey else { return }
        SVGOpeningImage.revealAndCache(
            in: webView, key: openingCacheKey, cache: openingImageCache
        ) { [weak self] image in
            guard let self, !isInvalidated else { return }
            canvasView.staticDrawing.remember(image)
        }
    }

    func proveWindowFrame(
        _ request: ImageCanvasWindowFrameRequest,
        deadline: PresentationReadinessDeadline,
        paintedViewport: WebKitViewportFrameReceipt? = nil,
        needsZoomPreview: Bool = false
    ) async throws {
        guard !isInvalidated,
              request.rendererSize.width > 0, request.rendererSize.height > 0,
              dimensionsMatch(canvasView.nativeSurfaceGeometry.visibleFrame.size, request.rendererSize)
        else { throw PresentationPreparationError.renderingFailed }

        try deadline.check()
        try Task.checkCancellation()
        if let paintedViewport, !needsZoomPreview, matchesViewport(paintedViewport) {
            return
        }

        let revision = canvasView.viewportRevision
        var rect = webView.convert(request.documentRect, from: canvasView).intersection(webView.bounds)
        if rect.isEmpty { rect = webView.bounds }
        var zoomPreview: NSImage?
        let metrics = try await frameProbe.confirmedViewport(in: webView, rect: rect, deadline: deadline) { image in
            if needsZoomPreview { zoomPreview = image }
        }
        try deadline.check()
        try Task.checkCancellation()
        guard !isInvalidated, revision == canvasView.viewportRevision else { throw CancellationError() }
        guard dimensionsMatch(canvasView.nativeSurfaceGeometry.visibleFrame.size, request.rendererSize),
              matchesViewport(metrics)
        else { throw PresentationPreparationError.renderingFailed }
        if let zoomPreview { canvasView.staticDrawing.remember(zoomPreview) }
    }

    private func matchesViewport(_ metrics: WebKitViewportFrameReceipt) -> Bool {
        let magnification = max(webView.magnification, 0.001)
        let expectedViewport = CGSize(
            width: webView.bounds.width / magnification,
            height: webView.bounds.height / magnification
        )
        let rootSize = source.sourceGeometry.naturalPointSize(backingScale: 1)
        return abs(metrics.scale - magnification) < 0.0001 * magnification
            && dimensionsMatch(metrics.viewportSize, expectedViewport, magnification: magnification)
            && dimensionsMatch(metrics.rootSize, rootSize, magnification: magnification)
    }

    func dimensionsMatch(
        _ lhs: CGSize,
        _ rhs: CGSize,
        magnification: CGFloat = 1
    ) -> Bool {
        let backingScale = max(webView.window?.backingScaleFactor ?? 1, 1)
        let tolerance = 1 / (max(magnification, 0.001) * backingScale) + 0.001
        return abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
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
        webView.stopLoading()
        sessionFailureHandler?(error)
    }

    private func waitForNavigation(
        _ navigation: WKNavigation,
        deadline: PresentationReadinessDeadline
    ) async throws {
        let receipt = frameProbe.navigationReceipt(for: navigation)
        navigationReceipt = receipt
        webEnvironment.navigationStarted(in: webView, scriptPolicy: scriptPolicy)
        defer {
            if navigationReceipt === receipt { navigationReceipt = nil }
        }
        try await withTaskCancellationHandler {
            try await frameProbe.waitForNavigation(receipt, timeout: deadline.remaining())
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.webView.stopLoading()
            }
        }
        webEnvironment.navigationFinished(in: webView, scriptPolicy: scriptPolicy)
    }

    private func applyPlaybackState() {
        guard isPrepared, !isInvalidated else { return }
        runtimeBridge.applyPlayback(isPlaying: isPlaying)
    }
}

package extension SVGPresentationController {
    func webViewWebContentProcessDidTerminate(_: WKWebView) {
        allowsViewReuse = false
        navigationReceipt?.failForWebContentTermination()
        guard isPrepared, !isInvalidated else { return }
        canvasView.staticDrawing.documentWillLoad()
        isPrepared = false
        preparationTask = nil
        recoveryRevision &+= 1
        let revision = recoveryRevision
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
