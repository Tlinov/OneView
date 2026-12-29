import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

@MainActor
struct ViewerSVGViewportReuseTests {
    @Test func switchingDrawingsReusesOnlyTheViewportAndResetsItsCamera() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("first.svg")
        let second = directory.appendingPathComponent("second.svg")
        try writeDrawing(to: first, width: 480, height: 384, fill: "#125694")
        try writeDrawing(to: second, width: 512, height: 288, fill: "#c56024")

        let viewer = ViewerModel()
        var reveals: [String] = []
        let coordinator = ViewerWindowCoordinator(
            viewer: viewer, controls: ViewerControls(), presentationTraceChannel: nil,
            presentWindow: { window in
                #expect(!window.isVisible)
                #expect(viewer.presentationHandoff == nil)
                #expect(viewer.pendingCandidate == nil)
                reveals.append(window.title)
            }
        )
        let window = coordinator.viewerWindow(prepareToOpen: true)
        defer {
            window.close()
            viewer.clearCommittedPresentation()
        }

        viewer.open([first, second])
        let original = try await mounted(first, in: coordinator)
        let firstSession = try #require(viewer.visibleFileContext?.asset.presentationSessionID)
        let scroll = try #require(original.canvasView.enclosingScrollView as? ImageCanvasScrollView)
        #expect(scroll.imagePointSize == CGSize(width: 480, height: 384))
        scroll.perform(.rotateRight)
        scroll.changeMagnification(by: 1.5)
        #expect(scroll.quarterTurns == 1)
        #expect(scroll.magnificationMode == .custom)
        #expect(scroll.presentationMagnification > scroll.fittedMagnification)

        var redraws = 0
        let observation = viewer.objectWillChange.sink { redraws += 1 }
        viewer.showNext()
        observation.cancel()
        #expect(redraws == 0)
        #expect(viewer.pendingAsset?.url == second.standardizedFileURL)
        #expect(viewer.visibleFileContext?.asset.presentationSessionID == firstSession)
        #expect(viewer.visibleFileContext?.position == 1)
        #expect(window.title == first.lastPathComponent)
        let replacement = try await mounted(second, in: coordinator)
        #expect(viewer.visibleFileContext?.position == 2)
        #expect(viewer.showsTopHeader)
        let secondSession = try #require(viewer.visibleFileContext?.asset.presentationSessionID)
        #expect(firstSession != secondSession)
        #expect(reveals == [first.lastPathComponent, second.lastPathComponent])
        #expect(replacement.canvasView !== original.canvasView)
        #expect(replacement.canvasView.enclosingScrollView === scroll)
        #expect(scroll.documentView === replacement.canvasView)
        #expect(original.canvasView.superview == nil)
        try checkFittedDrawing(replacement.canvasView, in: scroll, window: window)

        await viewer.presentationRetirement.wait()
        #expect(original.isInvalidated)
        #expect(!replacement.isInvalidated)
        #expect(scroll.documentView === replacement.canvasView)
    }

    private func mounted(
        _ url: URL, in coordinator: ViewerWindowCoordinator
    ) async throws -> SVGPresentationController {
        let viewer = coordinator.viewer
        // The window stays hidden, so request its normal host update for each file.
        coordinator.requestPresentation(awaiting: url)
        await viewer.loadingTask?.value
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        await coordinator.presentationTask?.value
        guard case let .presented(asset, .svg(svg)) = viewer.state else {
            throw PresentationPreparationError.renderingFailed
        }
        #expect(asset.id == url.standardizedFileURL)
        #expect(viewer.visibleFileContext?.asset.presentationSessionID == asset.presentationSessionID)
        #expect(coordinator.window?.title == url.lastPathComponent)
        #expect(svg.canvasView.inputSurface.assetURL == asset.id)
        #expect(svg.canvasView.window === coordinator.window)
        #expect(svg.canvasView.installedView == nil)
        return svg
    }

    private func checkFittedDrawing(
        _ canvas: SVGCanvasView, in scroll: ImageCanvasScrollView, window: NSWindow
    ) throws {
        let expected = CGSize(width: 512, height: 288)
        #expect(scroll.quarterTurns == 0)
        #expect(scroll.magnificationMode == .fitted)
        #expect(scroll.presentationMagnification == 1)
        #expect(canvas.intendedMagnification == 1)
        #expect(scroll.imagePointSize == expected)
        #expect(window.contentRect(forFrameRect: window.frame).size == expected)
        #expect(canvas.frame.size == expected)
        let frame = try #require(canvas.nativeImage)
        #expect(frame.width == Int(expected.width * window.backingScaleFactor))
        #expect(frame.height == Int(expected.height * window.backingScaleFactor))
    }

    private func writeDrawing(to url: URL, width: Int, height: Int, fill: String) throws {
        let drawing = """
        <svg xmlns="http://www.w3.org/2000/svg" width="\(width)" height="\(height)" viewBox="0 0 \(width) \(height)">
          <rect width="\(width)" height="\(height)" fill="\(fill)"/>
        </svg>
        """
        try Data(drawing.utf8).write(to: url)
    }
}
