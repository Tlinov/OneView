import CoreGraphics
@testable import Imagen
import Testing

struct ViewerControlsTests {
    @MainActor
    @Test func zoomResizesTheWindowBeforeTheCanvas() {
        let controls = ViewerControls()
        var receivedFactor: CGFloat?
        controls.resizeWindow = { factor in
            receivedFactor = factor
            return true
        }

        controls.perform(.zoomIn)

        #expect(receivedFactor == 1.25)
        guard case .fit = controls.canvasCommand.command else {
            Issue.record("Canvas must remain fitted while the window is resized")
            return
        }
    }

    @MainActor
    @Test func zoomFallsThroughToTheCanvasOnlyAtTheWindowBoundary() {
        let controls = ViewerControls()
        controls.resizeWindow = { _ in false }

        controls.perform(.zoomOut)

        guard case .zoomOut = controls.canvasCommand.command else {
            Issue.record("Canvas must receive zoom when the window cannot resize")
            return
        }
    }
}
