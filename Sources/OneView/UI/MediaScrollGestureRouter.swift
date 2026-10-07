import AppKit

package enum MediaScrollAxis: Equatable {
    case horizontal
    case vertical
}

package enum MediaScrollRoute: Equatable {
    case viewport
    case navigate(NavigationSwipe)
    case suppress
}

/// Waits for a stable gesture intent, then gives the stream to the viewport or
/// one navigation transition. A viewport may hand the live finger gesture to
/// navigation only after another full swipe threshold beyond its real edge.
package struct MediaScrollGestureRouter {
    private enum Owner {
        case viewport(MediaScrollAxis)
        case navigation
    }

    private var owner: Owner?
    private var gestureTracker = MediaGestureTracker()
    private var viewportEdgeTracker = MediaGestureTracker()
    private var isTrackingViewportEdge = false

    package init() {}

    package var ownsNavigation: Bool {
        if case .navigation = owner { return true }
        return false
    }

    package mutating func route(
        _ event: NSEvent,
        viewportCanConsume: (MediaGestureIntent) -> Bool,
        navigationIsAvailable: (NavigationSwipe) -> Bool
    ) -> MediaScrollRoute {
        let standalone = event.phase.isEmpty && event.momentumPhase.isEmpty
        let update = gestureTracker.consume(event)
        if update?.beginsSequence == true {
            owner = nil
        }

        let route: MediaScrollRoute = switch owner {
        case let .viewport(axis):
            routeOwnedViewport(
                event,
                along: axis,
                viewportCanConsume: viewportCanConsume,
                navigationIsAvailable: navigationIsAvailable
            )
        case .navigation:
            .suppress
        case nil:
            claimOwner(
                from: update?.progress,
                viewportCanConsume: viewportCanConsume,
                navigationIsAvailable: navigationIsAvailable
            )
        }

        if standalone || streamDidFinish(event) {
            reset()
        }
        return route
    }

    package mutating func reset() {
        owner = nil
        gestureTracker.reset()
        resetViewportEdge()
    }

    private mutating func claimOwner(
        from progress: MediaGestureProgress?,
        viewportCanConsume: (MediaGestureIntent) -> Bool,
        navigationIsAvailable: (NavigationSwipe) -> Bool
    ) -> MediaScrollRoute {
        guard let progress else { return .suppress }

        if let intent = progress.intent(
            minimumDistance: progress.viewportOwnershipThreshold,
            minimumDominanceRatio: 1.5
        ), viewportCanConsume(intent) {
            owner = .viewport(intent.axis)
            return .viewport
        }

        guard let intent = progress.intent(
            minimumDistance: progress.navigationThreshold
        ) else { return .suppress }
        if viewportCanConsume(intent) {
            owner = .viewport(intent.axis)
            return .viewport
        }
        guard navigationIsAvailable(intent.swipe) else { return .suppress }
        owner = .navigation
        return .navigate(intent.swipe)
    }

    private mutating func routeOwnedViewport(
        _ event: NSEvent,
        along axis: MediaScrollAxis,
        viewportCanConsume: (MediaGestureIntent) -> Bool,
        navigationIsAvailable: (NavigationSwipe) -> Bool
    ) -> MediaScrollRoute {
        // Momentum belongs to the viewport that produced it and can never turn
        // into a file or page transition.
        guard event.momentumPhase.isEmpty else { return .viewport }
        guard !event.phase.contains(.cancelled) else { return .suppress }
        guard let intent = eventIntent(event, along: axis) else { return .viewport }
        if viewportCanConsume(intent) {
            resetViewportEdge()
            return .viewport
        }

        if !isTrackingViewportEdge {
            viewportEdgeTracker.reset()
            isTrackingViewportEdge = true
        }
        let directionFactor: CGFloat = event.isDirectionInvertedFromDevice ? -1 : 1
        let horizontalDelta = axis == .horizontal
            ? event.scrollingDeltaX * directionFactor
            : 0
        let verticalDelta = axis == .vertical
            ? event.scrollingDeltaY * directionFactor
            : 0
        let progress = viewportEdgeTracker.update(
            horizontalDelta: horizontalDelta,
            verticalDelta: verticalDelta,
            hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas,
            isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice
        )
        guard let overflowIntent = progress.intent(
            minimumDistance: progress.navigationThreshold
        ), navigationIsAvailable(overflowIntent.swipe) else {
            // The rejected part is intentionally withheld from AppKit so the
            // document cannot rubber-band beyond its constrained canvas.
            return .suppress
        }
        owner = .navigation
        return .navigate(overflowIntent.swipe)
    }

    private func eventIntent(
        _ event: NSEvent,
        along axis: MediaScrollAxis
    ) -> MediaGestureIntent? {
        let directionFactor: CGFloat = event.isDirectionInvertedFromDevice ? -1 : 1
        let distance = switch axis {
        case .horizontal: event.scrollingDeltaX * directionFactor
        case .vertical: event.scrollingDeltaY * directionFactor
        }
        guard abs(distance) > CGFloat.ulpOfOne else { return nil }
        let direction: NavigationDirection = distance > 0 ? .next : .previous
        return MediaGestureIntent(
            swipe: axis == .horizontal ? .horizontal(direction) : .vertical(direction),
            isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice
        )
    }

    private mutating func resetViewportEdge() {
        viewportEdgeTracker.reset()
        isTrackingViewportEdge = false
    }

    /// A finger lift can be followed by phase-less momentum. The original view
    /// keeps its owner until that momentum ends; a replacement view starts with
    /// no owner and suppresses the orphaned tail.
    private func streamDidFinish(_ event: NSEvent) -> Bool {
        event.phase.contains(.cancelled)
            || event.momentumPhase.contains(.ended)
            || event.momentumPhase.contains(.cancelled)
    }
}
