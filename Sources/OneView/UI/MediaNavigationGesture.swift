import AppKit

package enum NavigationDirection: Equatable {
    case previous
    case next
}

package enum NavigationSwipe: Equatable {
    case horizontal(NavigationDirection)
    case vertical(NavigationDirection)
}

package struct MediaGestureIntent: Equatable {
    package let swipe: NavigationSwipe
    package let isDirectionInvertedFromDevice: Bool

    package var axis: MediaScrollAxis {
        switch swipe {
        case .horizontal: .horizontal
        case .vertical: .vertical
        }
    }

    package var deviceDelta: CGFloat {
        let normalizedDelta: CGFloat = switch swipe {
        case .horizontal(.next), .vertical(.next): 1
        case .horizontal(.previous), .vertical(.previous): -1
        }
        return isDirectionInvertedFromDevice ? -normalizedDelta : normalizedDelta
    }
}

package struct MediaGestureProgress {
    private static let preciseNavigationThreshold: CGFloat = 48
    private static let preciseViewportOwnershipThreshold: CGFloat = 8

    package let horizontalDistance: CGFloat
    package let verticalDistance: CGFloat
    package let hasPreciseScrollingDeltas: Bool
    package let isDirectionInvertedFromDevice: Bool

    package var navigationThreshold: CGFloat {
        hasPreciseScrollingDeltas ? Self.preciseNavigationThreshold : 1
    }

    package var viewportOwnershipThreshold: CGFloat {
        hasPreciseScrollingDeltas ? Self.preciseViewportOwnershipThreshold : 1
    }

    package func intent(
        minimumDistance: CGFloat,
        minimumDominanceRatio: CGFloat = 1
    ) -> MediaGestureIntent? {
        let horizontal = abs(horizontalDistance)
        let vertical = abs(verticalDistance)
        let dominant = max(horizontal, vertical)
        let crossAxis = min(horizontal, vertical)
        guard dominant >= minimumDistance,
              crossAxis == 0 || dominant >= crossAxis * minimumDominanceRatio
        else { return nil }

        let swipe: NavigationSwipe = if horizontal > vertical {
            .horizontal(horizontalDistance > 0 ? .next : .previous)
        } else {
            .vertical(verticalDistance > 0 ? .next : .previous)
        }
        return MediaGestureIntent(
            swipe: swipe,
            isDirectionInvertedFromDevice: isDirectionInvertedFromDevice
        )
    }
}

package struct MediaGestureUpdate {
    package let progress: MediaGestureProgress
    package let beginsSequence: Bool
    package let endsSequence: Bool
}

package struct MediaGestureTracker {
    private var horizontalDistance: CGFloat = 0
    private var verticalDistance: CGFloat = 0

    package mutating func update(
        horizontalDelta: CGFloat,
        verticalDelta: CGFloat,
        hasPreciseScrollingDeltas: Bool = true,
        isDirectionInvertedFromDevice: Bool = false
    ) -> MediaGestureProgress {
        horizontalDistance += horizontalDelta
        verticalDistance += verticalDelta
        return MediaGestureProgress(
            horizontalDistance: horizontalDistance,
            verticalDistance: verticalDistance,
            hasPreciseScrollingDeltas: hasPreciseScrollingDeltas,
            isDirectionInvertedFromDevice: isDirectionInvertedFromDevice
        )
    }

    package mutating func consume(_ event: NSEvent) -> MediaGestureUpdate? {
        guard event.momentumPhase.isEmpty else { return nil }
        if event.phase.contains(.cancelled) {
            reset()
            return nil
        }
        let standalone = event.phase.isEmpty
        let beginsSequence = event.phase.contains(.mayBegin)
            || event.phase.contains(.began)
            || standalone
        if beginsSequence {
            reset()
        }
        let directionFactor: CGFloat = event.isDirectionInvertedFromDevice ? -1 : 1
        let progress = update(
            horizontalDelta: event.scrollingDeltaX * directionFactor,
            verticalDelta: event.scrollingDeltaY * directionFactor,
            hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas,
            isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice
        )
        let endsSequence = event.phase.contains(.ended) || standalone
        if endsSequence {
            reset()
        }
        return MediaGestureUpdate(
            progress: progress,
            beginsSequence: beginsSequence,
            endsSequence: endsSequence
        )
    }

    package mutating func reset() {
        horizontalDistance = 0
        verticalDistance = 0
    }
}

package struct MediaNavigationGesture {
    private var tracker = MediaGestureTracker()
    private var didNavigate = false

    package mutating func update(
        horizontalDelta: CGFloat,
        verticalDelta: CGFloat,
        threshold: CGFloat
    ) -> NavigationSwipe? {
        navigate(
            using: tracker.update(
                horizontalDelta: horizontalDelta,
                verticalDelta: verticalDelta
            ),
            threshold: threshold
        )
    }

    package mutating func reset() {
        tracker.reset()
        didNavigate = false
    }

    package mutating func consume(_ event: NSEvent) -> NavigationSwipe? {
        guard let update = tracker.consume(event) else { return nil }
        if update.beginsSequence {
            didNavigate = false
        }
        let swipe = navigate(
            using: update.progress,
            threshold: update.progress.navigationThreshold
        )
        if update.endsSequence {
            didNavigate = false
        }
        return swipe
    }

    private mutating func navigate(
        using progress: MediaGestureProgress,
        threshold: CGFloat
    ) -> NavigationSwipe? {
        guard !didNavigate,
              let intent = progress.intent(minimumDistance: threshold)
        else { return nil }
        didNavigate = true
        return intent.swipe
    }
}
