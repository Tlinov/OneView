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
        let isHorizontal = abs(horizontalDistance) > abs(verticalDistance)
        let distance = isHorizontal ? horizontalDistance : verticalDistance

        guard abs(distance) >= threshold else { return nil }
        didNavigate = true
        let direction: NavigationDirection = distance > 0 ? .next : .previous
        return isHorizontal ? .horizontal(direction) : .vertical(direction)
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
        let directionFactor: CGFloat = event.isDirectionInvertedFromDevice ? -1 : 1
        let swipe = update(
            horizontalDelta: event.scrollingDeltaX * directionFactor,
            verticalDelta: event.scrollingDeltaY * directionFactor,
            threshold: threshold
        )
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) || !hasGesturePhase {
            reset()
        }
        return swipe
    }
}
