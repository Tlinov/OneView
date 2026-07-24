import AppKit

/// Converts AppKit's incremental magnification events into bounded
/// multiplicative steps shared by image and text viewports.
struct MagnificationGestureAccumulator {
    private var factor: CGFloat = 1

    mutating func reset() {
        factor = 1
    }

    mutating func consume(phase: NSEvent.Phase, magnification: CGFloat) -> CGFloat? {
        if phase.contains(.began) {
            reset()
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            reset()
            return nil
        }

        let eventFactor = min(max(1 + magnification, 0.1), 10)
        factor = min(max(factor * eventFactor, 0.1), 10)
        guard abs(factor - 1) >= 0.002 else { return nil }
        defer { reset() }
        return factor
    }
}
