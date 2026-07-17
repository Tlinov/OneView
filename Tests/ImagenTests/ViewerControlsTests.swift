@testable import Imagen
import Testing

struct ViewerControlsTests {
    @MainActor
    @Test func zoomIntentReachesTheCanvasBeforeWindowRouting() {
        let controls = ViewerControls()
        var resizeAttempts = 0
        controls.resizeWindow = { _ in
            resizeAttempts += 1
            return false
        }

        controls.perform(.zoomIn)

        #expect(resizeAttempts == 0)
        guard case .zoomIn = controls.canvasCommand.command else {
            Issue.record("Canvas must decide whether its own zoom or the window moves")
            return
        }
    }

    @MainActor
    @Test func fitCanvasPublishesAFitCommand() {
        let controls = ViewerControls()

        controls.fitCanvas()

        guard case .fit = controls.canvasCommand.command else {
            Issue.record("Fit must be delivered to the canvas")
            return
        }
    }
}
