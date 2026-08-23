@testable import OneView
import Testing

struct ViewerControlsTests {
    @MainActor
    @Test func repeatedCommandsRemainDistinctEvents() throws {
        let controls = ViewerControls()

        controls.perform(.zoomIn)
        let first = try #require(controls.command)
        controls.perform(.zoomIn)
        let second = try #require(controls.command)

        #expect(first.id != second.id)
        guard case .zoomIn = second.command else {
            Issue.record("Zoom intent must reach the canvas")
            return
        }
    }
}
