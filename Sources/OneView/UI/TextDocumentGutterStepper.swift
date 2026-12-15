import AppKit
import CoreGraphics

/// Translates real macOS mouse-wheel detents and trackpad scroll streams over
/// the line-number gutter into discrete logical-line steps.
package struct GutterLineScrollStepper {
    private static let firstPreciseStepThreshold: CGFloat = 5
    private static let continuousPreciseStepInterval: CGFloat = 14
    private static let momentumPreciseStepInterval: CGFloat = 18
    private static let fingerLiftNudgeThreshold: CGFloat = 2
    private static let maximumDiscreteStepsPerTick = 8

    private var preciseAccumulator: CGFloat = 0
    private var steppedInGesture = false

    package init() {}

    package mutating func reset() {
        preciseAccumulator = 0
        steppedInGesture = false
    }

    package mutating func consume(_ event: NSEvent) -> Int {
        consume(
            scrollingDeltaY: event.scrollingDeltaY,
            hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas,
            phase: event.phase,
            momentumPhase: event.momentumPhase
        )
    }

    package mutating func consume(
        scrollingDeltaY: CGFloat,
        hasPreciseScrollingDeltas: Bool,
        phase: NSEvent.Phase = [],
        momentumPhase: NSEvent.Phase = []
    ) -> Int {
        guard scrollingDeltaY.isFinite else { return 0 }
        let scrollDown = -scrollingDeltaY
        guard hasPreciseScrollingDeltas else {
            return consumeDiscrete(scrollDown: scrollDown)
        }
        return consumePrecise(
            scrollDown: scrollDown,
            phase: phase,
            momentumPhase: momentumPhase
        )
    }

    private mutating func consumeDiscrete(scrollDown: CGFloat) -> Int {
        reset()
        guard abs(scrollDown) > CGFloat.ulpOfOne else { return 0 }
        let sign = scrollDown > 0 ? 1 : -1
        let magnitude = abs(scrollDown)
        if magnitude <= 2 { return sign }
        let count = min(
            Self.maximumDiscreteStepsPerTick,
            max(1, Int(round(magnitude / 2)))
        )
        return sign * count
    }

    private mutating func consumePrecise(
        scrollDown: CGFloat,
        phase: NSEvent.Phase,
        momentumPhase: NSEvent.Phase
    ) -> Int {
        if phase.contains(.cancelled) || momentumPhase.contains(.cancelled) {
            reset()
            return 0
        }
        if phase.contains(.began) || phase.contains(.mayBegin) {
            reset()
        }

        let isMomentum = !momentumPhase.isEmpty
        var steps = accumulatePreciseSteps(scrollDown: scrollDown, isMomentum: isMomentum)

        let shouldStepOnLift = phase.contains(.ended)
            && !steppedInGesture
            && abs(preciseAccumulator) >= Self.fingerLiftNudgeThreshold
        if shouldStepOnLift {
            steps += preciseAccumulator > 0 ? 1 : -1
            steppedInGesture = true
            preciseAccumulator = 0
        }
        if momentumPhase.contains(.ended) {
            reset()
        }
        return steps
    }

    private mutating func accumulatePreciseSteps(
        scrollDown: CGFloat,
        isMomentum: Bool
    ) -> Int {
        guard abs(scrollDown) > 0.001 else { return 0 }
        if preciseAccumulator != 0, (scrollDown > 0) != (preciseAccumulator > 0) {
            preciseAccumulator = 0
            steppedInGesture = false
        }
        preciseAccumulator += scrollDown
        let interval = isMomentum
            ? Self.momentumPreciseStepInterval
            : Self.continuousPreciseStepInterval
        let firstThreshold = isMomentum
            ? Self.momentumPreciseStepInterval
            : Self.firstPreciseStepThreshold

        var steps = 0
        while true {
            let threshold = steppedInGesture ? interval : firstThreshold
            guard abs(preciseAccumulator) >= threshold else { break }
            let sign = preciseAccumulator > 0 ? 1 : -1
            steps += sign
            steppedInGesture = true
            let remaining = max(0, abs(preciseAccumulator) - interval)
            preciseAccumulator = CGFloat(sign) * remaining
        }
        return steps
    }
}

extension TextDocumentWebView {
    func updateGutterBounds(_ rect: CGRect?) {
        lineNumbersBounds = rect
        if rect == nil {
            gutterStepper.reset()
        }
    }

    func consumeGutterLineScroll(_ event: NSEvent) -> Bool {
        guard let bounds = lineNumbersBounds,
              event.modifierFlags.isDisjoint(with: [.command, .control, .shift, .option])
        else { return false }

        let clientPoint = cssClientPoint(for: event)
        guard bounds.contains(clientPoint) else {
            gutterStepper.reset()
            return false
        }

        let horizontalDominant = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        guard !horizontalDominant else {
            gutterStepper.reset()
            return false
        }

        let steps = gutterStepper.consume(event)
        if steps != 0 {
            let clientX = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), clientPoint.x)
            let clientY = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), clientPoint.y)
            evaluateJavaScript(
                "window.OneViewDocumentBridge?.stepGutterLines?.(\(steps), \(clientX), \(clientY))"
            ) { _, _ in }
        }
        return true
    }
}
