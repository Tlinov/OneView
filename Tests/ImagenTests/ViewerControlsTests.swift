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
            return WindowZoomResult(resizedWindow: true, canvasFactor: nil)
        }

        controls.perform(.zoomIn)

        #expect(receivedFactor == 1.25)
        guard case .fit = controls.canvasCommand.command else {
            Issue.record("Canvas must remain fitted while the window is resized")
            return
        }
    }

    @MainActor
    @Test func zoomFallsThroughToTheCanvasAtTheWindowBoundary() {
        let controls = ViewerControls()
        controls.resizeWindow = { factor in
            WindowZoomResult(resizedWindow: false, canvasFactor: factor)
        }

        controls.perform(.zoomOut)

        guard case let .zoomBy(factor) = controls.canvasCommand.command else {
            Issue.record("Canvas must receive zoom when the window cannot resize")
            return
        }
        #expect(factor == 0.8)
    }

    @MainActor
    @Test func zoomPassesTheUnconsumedFactorToCanvasAtTheSecondBoundary() {
        let controls = ViewerControls()
        controls.resizeWindow = { _ in
            WindowZoomResult(resizedWindow: true, canvasFactor: 1.1)
        }

        controls.perform(.zoomIn)

        guard case let .fitThenZoom(factor) = controls.canvasCommand.command else {
            Issue.record("The boundary-crossing zoom must resize and zoom in one command")
            return
        }
        #expect(factor == 1.1)
    }
}
