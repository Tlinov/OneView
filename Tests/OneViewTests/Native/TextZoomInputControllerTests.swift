import AppKit
@testable import OneView
import Testing

struct TextZoomInputControllerTests {
    @MainActor
    @Test func newlyMountedViewportIgnoresTheCommandThatPredatesIt() throws {
        let controls = ViewerControls()
        controls.perform(.zoomIn)
        let command = try #require(controls.command)
        let controller = TextZoomInputController(lastCommandID: command.id)

        #expect(controller.command(for: command) == nil)
        controls.perform(.zoomOut)
        #expect(controller.command(for: controls.command) == .zoomOut)
    }

    @Test func magnificationGestureEmitsFactorsUntilTheGestureEnds() throws {
        let controller = TextZoomInputController()
        let began = try #require(controller.step(
            phase: .began,
            magnification: 0.1
        ))
        let changed = try #require(controller.step(
            phase: .changed,
            magnification: 0.1
        ))

        #expect(began.factor > 1)
        #expect(changed.factor > 1)
        #expect(controller.step(
            phase: .ended,
            magnification: 0
        ) == nil)

        let nextGesture = try #require(controller.step(
            phase: .changed,
            magnification: 0.1
        ))
        #expect(nextGesture.factor > 1)
    }
}
