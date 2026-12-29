import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

@MainActor
@Suite(.serialized)
struct ViewerHiddenWindowTests {
    @Test func windowBindsAnAlreadyRequestedDrawingAndRevealsItOnce() async throws {
        let fixture = try HiddenSVGWindow()
        defer { fixture.close() }
        let viewer = fixture.viewer
        let second = fixture.url.deletingLastPathComponent().appendingPathComponent("second.svg")
        try FileManager.default.copyItem(at: fixture.url, to: second)
        let opening = try #require(viewer.candidateFactory.beginSVGOpening(
            fixture.url, backing: NSScreen.main?.backingScaleFactor ?? 1,
            available: CGSize(width: 720, height: 520), minimum: ViewerWindowSizingPolicy.minimumViewport
        ))
        viewer.open([fixture.url, second], svgOpening: opening)
        #expect(viewer.showsOpeningStatus)
        #expect(!fixture.coordinator.hasWindow)
        #expect(fixture.window.title == fixture.url.lastPathComponent)
        fixture.coordinator.requestPresentation(awaiting: fixture.url)
        await viewer.loadingTask?.value
        await fixture.finishMount()

        let asset = try #require(viewer.visibleFileContext?.asset)
        #expect(asset.id == fixture.url.standardizedFileURL)
        #expect(viewer.catalog.map(\.url) == [fixture.url, second].map(\.standardizedFileURL))
        #expect(fixture.revealedSessions == [asset.presentationSessionID])
        #expect(!viewer.showsOpeningStatus)
        #expect(viewer.presentationHandoff == nil)
        #expect(fixture.revealedCanvas?.nativeImage != nil)
    }

    @Test func aHiddenWindowRevealsTheSameCanvasAndFrameOnlyAfterItsReceipt() async throws {
        let fixture = try HiddenSVGWindow()
        defer { fixture.close() }
        let (asset, svg) = try await fixture.stage()
        let canvas = svg.canvasView
        let frame = try #require(canvas.nativeImage)

        fixture.mount(canvas)
        await fixture.finishMount()

        #expect(fixture.revealedSessions == [asset.presentationSessionID])
        #expect(fixture.revealedCanvas === canvas)
        #expect(canvas.nativeImage === frame)
        #expect(fixture.coordinator.pendingPresentationAssetID == nil)
        #expect(!fixture.window.isVisible)
    }

    @Test func closingBetweenTransferAndReceiptRetiresTheUnacceptedDrawing() async throws {
        let fixture = try HiddenSVGWindow()
        defer { fixture.close() }
        let (_, svg) = try await fixture.stage()

        fixture.mount(svg.canvasView)
        fixture.coordinator.handleWindowClosed()
        await fixture.finishMount()

        #expect(fixture.revealedSessions.isEmpty)
        #expect(fixture.coordinator.pendingPresentationAssetID == nil)
        #expect(fixture.viewer.presentationHandoff == nil)
        #expect(fixture.viewer.pendingCandidate == nil)
        #expect(fixture.viewer.committedPresentation == nil)
        #expect(svg.isInvalidated)
        #expect(svg.canvasView.nativeImage == nil)
        #expect(svg.canvasView.installedView == nil)
    }

    @Test func reopeningTheSameURLBeforeTheReceiptRevealsOnlyTheNewSession() async throws {
        let fixture = try HiddenSVGWindow()
        defer { fixture.close() }
        let (oldAsset, oldSVG) = try await fixture.stage()
        fixture.mount(oldSVG.canvasView)
        fixture.viewer.cancelOpening()
        #expect(fixture.coordinator.pendingPresentationAssetID == nil)
        #expect(!fixture.coordinator.matchesOpenFile(fixture.url))
        #expect(fixture.coordinator.canAcceptOpenInPlace)

        fixture.viewer.open(fixture.url)
        fixture.coordinator.requestPresentation(awaiting: fixture.url)
        await fixture.viewer.loadingTask?.value
        await fixture.finishMount()

        let current = try #require(fixture.viewer.visibleFileContext?.asset)
        #expect(current.id == oldAsset.id)
        #expect(current.presentationSessionID != oldAsset.presentationSessionID)
        #expect(fixture.revealedSessions == [current.presentationSessionID])
        #expect(fixture.revealedCanvas !== oldSVG.canvasView)
        #expect(oldSVG.isInvalidated)
        #expect(oldSVG.canvasView.nativeImage == nil)
    }
}

/// Keep AppKit, SwiftUI and the real file loader. Replace only the operation
/// that would activate the application and order the window on the desktop.
@MainActor
private final class HiddenSVGWindow {
    let viewer = ViewerModel()
    let url: URL
    private(set) var revealedSessions: [UUID] = []
    private(set) weak var revealedCanvas: SVGCanvasView?
    lazy var coordinator: ViewerWindowCoordinator = .init(
        viewer: viewer,
        controls: ViewerControls(),
        presentationTraceChannel: nil,
        presentWindow: { [weak self] window in self?.recordReveal(window) }
    )
    lazy var window: NSWindow = coordinator.viewerWindow(prepareToOpen: true)

    init() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        url = directory.appendingPathComponent("drawing.svg")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let drawing = """
        <svg xmlns="http://www.w3.org/2000/svg" width="480" height="320" viewBox="0 0 480 320">
          <rect width="480" height="320" fill="#125694"/>
        </svg>
        """
        do {
            try Data(drawing.utf8).write(to: url)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    func stage() async throws -> (ImageAsset, SVGPresentationController) {
        let opening = try #require(viewer.candidateFactory.beginSVGOpening(
            url, backing: window.backingScaleFactor, available: window.screen?.visibleFrame.size ?? .zero,
            minimum: ViewerWindowSizingPolicy.minimumViewport
        ))
        // Withhold the reveal request until the real candidate has committed.
        // This leaves a deterministic checkpoint before the SwiftUI transfer.
        viewer.open(url, svgOpening: opening)
        await viewer.loadingTask?.value
        guard case let .presented(asset, .svg(svg)) = viewer.state else {
            throw PresentationPreparationError.renderingFailed
        }
        #expect(viewer.pendingCandidate?.state == .committed)
        #expect(viewer.presentationHandoff?.presentationSessionID == asset.presentationSessionID)
        #expect(viewer.visibleFileContext == nil)
        #expect(svg.canvasView.superview == nil)
        #expect(svg.canvasView.window == nil)
        #expect(coordinator.preparationHostView?.stagedCanvas === svg.canvasView)
        #expect(svg.canvasView.preparationHost?.window === window)
        let image = try #require(svg.canvasView.nativeImage)
        #expect(image.width == Int(480 * window.backingScaleFactor))
        #expect(image.height == Int(320 * window.backingScaleFactor))
        #expect(svg.canvasView.installedView == nil)
        #expect(revealedSessions.isEmpty)
        return (asset, svg)
    }

    func mount(_ canvas: SVGCanvasView) {
        coordinator.requestPresentation(awaiting: url)
        #expect(canvas.enclosingScrollView?.documentView === canvas)
        #expect(canvas.window === window)
        #expect(canvas.preparationHost == nil)
        #expect(coordinator.preparationHostView?.subviews.isEmpty == true)
        #expect(viewer.presentationHandoff != nil)
        #expect(revealedSessions.isEmpty)
    }

    func finishMount() async {
        // Queue behind ZoomableSVGCanvas's deferred receipt, then join the
        // reveal it scheduled. No polling, simulated display or forced layout.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        await coordinator.presentationTask?.value
    }

    func close() {
        window.close()
        viewer.clearCommittedPresentation()
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    private func recordReveal(_ presented: NSWindow) {
        #expect(presented === window)
        #expect(!presented.isVisible)
        #expect(presented.contentView === coordinator.windowMaterial?.glassView)
        #expect(viewer.pendingAsset == nil)
        #expect(viewer.pendingCandidate == nil)
        #expect(viewer.presentationHandoff == nil)
        guard case let .presented(asset, .svg(svg)) = viewer.state else {
            Issue.record("The window requested a reveal without the SVG")
            return
        }
        let canvas = svg.canvasView
        #expect(viewer.visibleFileContext?.asset.presentationSessionID == asset.presentationSessionID)
        #expect(presented.title == asset.name)
        #expect(canvas.window === presented)
        #expect(canvas.enclosingScrollView?.documentView === canvas)
        #expect(canvasCount(in: presented.contentView) == 1)
        #expect(canvas.nativeImage != nil)
        #expect(canvas.installedView == nil)
        revealedSessions.append(asset.presentationSessionID)
        revealedCanvas = canvas
    }

    private func canvasCount(in view: NSView?) -> Int {
        guard let view else { return 0 }
        if view is SVGCanvasView { return 1 }
        return view.subviews.reduce(0) { $0 + canvasCount(in: $1) }
    }
}
