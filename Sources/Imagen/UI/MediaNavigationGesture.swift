import AppKit

enum NavigationDirection: Equatable {
    case previous
    case next
}

enum NavigationSwipe: Equatable {
    case horizontal(NavigationDirection)
    case vertical(NavigationDirection)
}

struct MediaGestureIntent: Equatable {
    let swipe: NavigationSwipe
    let isDirectionInvertedFromDevice: Bool

    var axis: MediaScrollAxis {
        switch swipe {
        case .horizontal: .horizontal
        case .vertical: .vertical
        }
    }

    var deviceDelta: CGFloat {
        let normalizedDelta: CGFloat = switch swipe {
        case .horizontal(.next), .vertical(.next): 1
        case .horizontal(.previous), .vertical(.previous): -1
        }
        return isDirectionInvertedFromDevice ? -normalizedDelta : normalizedDelta
    }
}

struct MediaGestureProgress {
    private static let preciseNavigationThreshold: CGFloat = 56
    private static let preciseViewportOwnershipThreshold: CGFloat = 8

    let horizontalDistance: CGFloat
    let verticalDistance: CGFloat
    let hasPreciseScrollingDeltas: Bool
    let isDirectionInvertedFromDevice: Bool

    var navigationThreshold: CGFloat {
        hasPreciseScrollingDeltas ? Self.preciseNavigationThreshold : 1
    }

    var viewportOwnershipThreshold: CGFloat {
        hasPreciseScrollingDeltas ? Self.preciseViewportOwnershipThreshold : 1
    }

    func intent(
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

struct MediaGestureUpdate {
    let progress: MediaGestureProgress
    let beginsSequence: Bool
    let endsSequence: Bool
}

struct MediaGestureTracker {
    private var horizontalDistance: CGFloat = 0
    private var verticalDistance: CGFloat = 0

    mutating func update(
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

    mutating func consume(_ event: NSEvent) -> MediaGestureUpdate? {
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

    mutating func reset() {
        horizontalDistance = 0
        verticalDistance = 0
    }
}

struct MediaNavigationGesture {
    private var tracker = MediaGestureTracker()
    private var didNavigate = false

    mutating func update(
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

    mutating func reset() {
        tracker.reset()
        didNavigate = false
    }

    mutating func consume(_ event: NSEvent) -> NavigationSwipe? {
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
