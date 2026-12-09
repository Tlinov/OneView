import AppKit
import CoreGraphics
@testable import OneView
import Testing

struct SmoothWheelScrollAnimatorTests {
    @Test func discreteVerticalWheelEventsActivateSmoothingWhileTrackpadAndModifiersPassThrough() {
        #expect(SmoothWheelScrollPhysics.shouldSmooth(
            .init(hasPreciseScrollingDeltas: false, scrollingDelta: CGVector(dx: 0, dy: -2)),
            reduceMotion: false
        ))
        // Trackpad & Magic Mouse emit precise deltas and phases — must stay native.
        #expect(!SmoothWheelScrollPhysics.shouldSmooth(
            .init(hasPreciseScrollingDeltas: true, phase: .changed, scrollingDelta: CGVector(dx: 0, dy: -12)),
            reduceMotion: false
        ))
        // Reduce Motion disables animated wheel gliding.
        #expect(!SmoothWheelScrollPhysics.shouldSmooth(
            .init(hasPreciseScrollingDeltas: false, scrollingDelta: CGVector(dx: 0, dy: -2)),
            reduceMotion: true
        ))
        // Command-scroll zoom and Shift-horizontal scroll are never intercepted.
        #expect(!SmoothWheelScrollPhysics.shouldSmooth(
            .init(hasPreciseScrollingDeltas: false, modifierFlags: .command, scrollingDelta: CGVector(dx: 0, dy: -2)),
            reduceMotion: false
        ))
        #expect(!SmoothWheelScrollPhysics.shouldSmooth(
            .init(hasPreciseScrollingDeltas: false, modifierFlags: .shift, scrollingDelta: CGVector(dx: 0, dy: -2)),
            reduceMotion: false
        ))
    }

    @Test func exponentialGlideConvergesAccuratelyAndIsFrameRateIndependent() {
        var physics60 = SmoothWheelScrollPhysics()
        var physics120 = SmoothWheelScrollPhysics()
        let impulse = SmoothWheelScrollPhysics.verticalDownImpulse(forScrollingDeltaY: -3)
        #expect(impulse == 66)

        physics60.addImpulse(impulse)
        physics120.addImpulse(impulse)

        var moved60: CGFloat = 0
        var moved120: CGFloat = 0
        for _ in 0 ..< 6 {
            moved60 += physics60.step(deltaTime: 1.0 / 60.0)
        }
        for _ in 0 ..< 12 {
            moved120 += physics120.step(deltaTime: 1.0 / 120.0)
        }
        // Continuous-time integration must travel the same distance in 100 ms on 60 Hz and 120 Hz.
        #expect(abs(moved60 - moved120) < 0.05)
        #expect(moved120 > impulse * 0.6 && moved120 < impulse * 0.75)

        while physics120.isActive {
            moved120 += physics120.step(deltaTime: 1.0 / 120.0)
        }
        #expect(abs(moved120 - impulse) < 0.001)
    }

    @Test func reversingWheelDirectionDiscardsOpposingTailImmediately() {
        var physics = SmoothWheelScrollPhysics()
        physics.addImpulse(120)
        _ = physics.step(deltaTime: 1.0 / 120.0)
        #expect(physics.remainingDelta > 0)

        physics.addImpulse(-44)
        #expect(physics.remainingDelta == -44)
        let firstReverseStep = physics.step(deltaTime: 1.0 / 120.0)
        #expect(firstReverseStep < 0)
    }
}
