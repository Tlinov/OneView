import AppKit
@testable import OneView
import Testing

struct GutterLineScrollStepperTests {
    @Test func slowDiscreteMouseWheelDetentsAlwaysStepOneLineImmediately() {
        var stepper = GutterLineScrollStepper()

        // macOS sends tiny scrollingDeltaY for slow mouse wheel notches.
        #expect(stepper.consume(scrollingDeltaY: -0.1, hasPreciseScrollingDeltas: false) == 1)
        #expect(stepper.consume(scrollingDeltaY: -1, hasPreciseScrollingDeltas: false) == 1)
        #expect(stepper.consume(scrollingDeltaY: 0.25, hasPreciseScrollingDeltas: false) == -1)
        #expect(stepper.consume(scrollingDeltaY: 1, hasPreciseScrollingDeltas: false) == -1)

        // Faster spin scales smoothly without wild jumping.
        #expect(stepper.consume(scrollingDeltaY: -6, hasPreciseScrollingDeltas: false) == 3)
        #expect(stepper.consume(scrollingDeltaY: -40, hasPreciseScrollingDeltas: false) == 8)
    }

    @Test func gentleTrackpadNudgeStepsImmediatelyAndContinuesRhythmically() {
        var stepper = GutterLineScrollStepper()

        #expect(stepper.consume(scrollingDeltaY: 0, hasPreciseScrollingDeltas: true, phase: .began) == 0)
        #expect(stepper.consume(scrollingDeltaY: -3, hasPreciseScrollingDeltas: true, phase: .changed) == 0)
        #expect(stepper.consume(scrollingDeltaY: -3, hasPreciseScrollingDeltas: true, phase: .changed) == 1)

        // Subsequent lines in the same continuous gesture step every 14pt.
        #expect(stepper.consume(scrollingDeltaY: -10, hasPreciseScrollingDeltas: true, phase: .changed) == 0)
        #expect(stepper.consume(scrollingDeltaY: -5, hasPreciseScrollingDeltas: true, phase: .changed) == 1)

        // Reversing direction resets immediately and triggers after 5pt.
        #expect(stepper.consume(scrollingDeltaY: 5, hasPreciseScrollingDeltas: true, phase: .changed) == -1)
    }

    @Test func tinyTrackpadMicroFlickStepsOnFingerLift() {
        var stepper = GutterLineScrollStepper()

        #expect(stepper.consume(scrollingDeltaY: -2.5, hasPreciseScrollingDeltas: true, phase: .began) == 0)
        #expect(stepper.consume(scrollingDeltaY: 0, hasPreciseScrollingDeltas: true, phase: .ended) == 1)
    }
}
