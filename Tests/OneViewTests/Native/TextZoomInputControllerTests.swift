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

    @Test func magnificationGestureKeepsOneScreenAnchorUntilItEnds() throws {
        let controller = TextZoomInputController()
        let initialAnchor = CGPoint(x: 320, y: 480)
        let began = try #require(controller.step(
            phase: .began,
            magnification: 0.1,
            viewportAnchor: initialAnchor,
            screenAnchor: CGPoint(x: 900, y: 700)
        ))
        let changed = try #require(controller.step(
            phase: .changed,
            magnification: 0.1,
            viewportAnchor: CGPoint(x: 410, y: 570),
            screenAnchor: CGPoint(x: 980, y: 760)
        ))

        #expect(began.viewportAnchor == initialAnchor)
        #expect(changed.viewportAnchor == initialAnchor)
        #expect(began.screenAnchor == CGPoint(x: 900, y: 700))
        #expect(changed.screenAnchor == began.screenAnchor)
        #expect(controller.step(
            phase: .ended,
            magnification: 0,
            viewportAnchor: CGPoint(x: 410, y: 570),
            screenAnchor: CGPoint(x: 980, y: 760)
        ) == nil)

        let nextGesture = try #require(controller.step(
            phase: .changed,
            magnification: 0.1,
            viewportAnchor: CGPoint(x: 600, y: 700),
            screenAnchor: CGPoint(x: 1100, y: 820)
        ))
        #expect(nextGesture.viewportAnchor == CGPoint(x: 600, y: 700))
        #expect(nextGesture.screenAnchor == CGPoint(x: 1100, y: 820))
    }
}
