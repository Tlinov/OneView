import AppKit

enum NavigationDirection: Equatable {
    case previous
    case next
}

enum NavigationSwipe: Equatable {
    case horizontal(NavigationDirection)
    case vertical(NavigationDirection)
}

struct MediaNavigationGesture {
    private var horizontalDistance: CGFloat = 0
    private var verticalDistance: CGFloat = 0
    private var didNavigate = false

    mutating func update(
        horizontalDelta: CGFloat,
        verticalDelta: CGFloat,
        threshold: CGFloat
    ) -> NavigationSwipe? {
        guard !didNavigate else { return nil }

        horizontalDistance += horizontalDelta
        verticalDistance += verticalDelta
        let distance = max(abs(horizontalDistance), abs(verticalDistance))

        guard distance >= threshold else { return nil }
        didNavigate = true
        return Self.intent(
            horizontalDelta: horizontalDistance,
            verticalDelta: verticalDistance
        )
    }

    mutating func reset() {
        horizontalDistance = 0
        verticalDistance = 0
        didNavigate = false
    }

    mutating func consume(_ event: NSEvent) -> NavigationSwipe? {
        guard event.momentumPhase.isEmpty else { return nil }

        let hasGesturePhase = !event.phase.isEmpty
        if event.phase.contains(.began) || !hasGesturePhase {
            reset()
        }
        let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 56 : 1
        let delta = Self.normalizedDelta(for: event)
        let swipe = update(
            horizontalDelta: delta.horizontal,
            verticalDelta: delta.vertical,
            threshold: threshold
        )
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) || !hasGesturePhase {
            reset()
        }
        return swipe
    }

    static func intent(for event: NSEvent) -> NavigationSwipe? {
        let delta = normalizedDelta(for: event)
        return intent(
            horizontalDelta: delta.horizontal,
            verticalDelta: delta.vertical
        )
    }

    private static func normalizedDelta(
        for event: NSEvent
    ) -> (horizontal: CGFloat, vertical: CGFloat) {
        let directionFactor: CGFloat = event.isDirectionInvertedFromDevice ? -1 : 1
        return (
            event.scrollingDeltaX * directionFactor,
            event.scrollingDeltaY * directionFactor
        )
    }

    private static func intent(
        horizontalDelta: CGFloat,
        verticalDelta: CGFloat
    ) -> NavigationSwipe? {
        let horizontal = abs(horizontalDelta)
        let vertical = abs(verticalDelta)
        guard horizontal > 0 || vertical > 0 else { return nil }
        if horizontal > vertical {
            return .horizontal(horizontalDelta > 0 ? .next : .previous)
        }
        return .vertical(verticalDelta > 0 ? .next : .previous)
    }
}
