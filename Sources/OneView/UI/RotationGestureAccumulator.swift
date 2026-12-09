import AppKit

package enum MediaRotationDirection: Equatable {
    case counterClockwise
    case clockwise

    package var quarterTurnDelta: Int {
        switch self {
        case .counterClockwise: 3
        case .clockwise: 1
        }
    }
}

/// Converts AppKit's incremental trackpad rotation events (`NSEvent.rotation`,
/// positive counter-clockwise, negative clockwise) into quarter-turn steps.
package struct RotationGestureAccumulator {
    package static let initialStepThresholdDegrees: CGFloat = 28
    package static let subsequentStepThresholdDegrees: CGFloat = 65

    private var accumulatedDegrees: CGFloat = 0
    private var lastTriggeredDirection: MediaRotationDirection?

    package init() {}

    package mutating func reset() {
        accumulatedDegrees = 0
        lastTriggeredDirection = nil
    }

    package mutating func consume(
        phase: NSEvent.Phase,
        rotation: CGFloat
    ) -> MediaRotationDirection? {
        if phase.contains(.began) || phase.contains(.mayBegin) {
            reset()
        }
        if phase.contains(.cancelled) {
            reset()
            return nil
        }
        let endsSequence = phase.contains(.ended) || phase.isEmpty
        defer {
            if endsSequence {
                reset()
            }
        }
        guard rotation.isFinite, abs(rotation) > 0.001 else { return nil }
        accumulatedDegrees += rotation
        let candidate: MediaRotationDirection = accumulatedDegrees > 0
            ? .counterClockwise
            : .clockwise
        let threshold = lastTriggeredDirection == candidate
            ? Self.subsequentStepThresholdDegrees
            : Self.initialStepThresholdDegrees
        guard abs(accumulatedDegrees) >= threshold else { return nil }
        accumulatedDegrees = 0
        lastTriggeredDirection = candidate
        return candidate
    }
}

/// Translates mouse wheel ticks and modifier-scroll gestures into bounded
/// multiplicative zoom steps anchored at the pointer.
package enum MouseWheelZoomPolicy {
    private static let zoomModifierMask: NSEvent.ModifierFlags = [
        .command,
        .option,
        .control,
    ]

    package static func hasZoomModifier(_ modifierFlags: NSEvent.ModifierFlags) -> Bool {
        !modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .isDisjoint(with: zoomModifierMask)
    }

    package static func factor(
        for event: NSEvent,
        allowsUnmodifiedDiscreteWheel: Bool
    ) -> CGFloat? {
        guard event.momentumPhase.isEmpty,
              !event.phase.contains(.cancelled)
        else { return nil }

        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let usesModifier = hasZoomModifier(modifiers)
        let usesDiscreteWheel = allowsUnmodifiedDiscreteWheel
            && !event.hasPreciseScrollingDeltas
            && event.phase.isEmpty
            && modifiers.isEmpty
            && abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)
        guard usesModifier || usesDiscreteWheel else { return nil }

        if event.hasPreciseScrollingDeltas {
            let delta = event.scrollingDeltaY
            guard abs(delta) >= 0.01,
                  abs(delta) >= abs(event.scrollingDeltaX)
            else { return nil }
            let clamped = min(max(delta, -120), 120)
            let factor = CGFloat(pow(1.006, Double(clamped)))
            return abs(factor - 1) >= 0.002 ? factor : nil
        } else {
            let rawDelta = event.deltaY != 0 ? event.deltaY : event.scrollingDeltaY
            guard abs(rawDelta) >= 0.001,
                  abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX)
            else { return nil }
            let clamped = min(max(rawDelta, -4), 4)
            let factor = CGFloat(pow(1.15, Double(clamped)))
            return abs(factor - 1) >= 0.002 ? factor : nil
        }
    }
}
