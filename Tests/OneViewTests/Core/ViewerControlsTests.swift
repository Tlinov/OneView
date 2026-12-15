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

    @Test func rotationGestureAccumulatorCommitsQuarterTurnsWithoutReleaseBounce() {
        var accumulator = RotationGestureAccumulator()

        #expect(accumulator.consume(phase: .began, rotation: 14) == nil)
        #expect(accumulator.consume(phase: .changed, rotation: 16) == .counterClockwise)
        #expect(accumulator.consume(phase: .changed, rotation: 20) == nil)
        #expect(accumulator.consume(phase: .changed, rotation: -12) == nil)
        #expect(accumulator.consume(phase: .ended, rotation: 0) == nil)

        #expect(accumulator.consume(phase: .began, rotation: -30) == .clockwise)
        #expect(accumulator.consume(phase: .ended, rotation: 0) == nil)
    }
}
