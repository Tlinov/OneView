import AppKit

enum MediaScrollAxis: Equatable {
    case horizontal
    case vertical
}

enum MediaScrollRoute: Equatable {
    case viewport
    case navigate(NavigationSwipe)
    case suppress
}

/// Chooses one owner when a scroll gesture begins and keeps that owner until
/// the fingers and their momentum have finished.
struct MediaScrollGestureRouter {
    private enum Owner {
        case viewport
        case navigation(MediaScrollAxis)
        case suppressed
    }

    private var owner: Owner?
    private var navigationDistance: CGFloat = 0
    private var didNavigate = false

    mutating func route(
        _ event: NSEvent,
        viewportCanConsume: (MediaScrollAxis, NSEvent) -> Bool,
        navigationIsAvailable: (NavigationSwipe) -> Bool
    ) -> MediaScrollRoute {
        let standalone = event.phase.isEmpty && event.momentumPhase.isEmpty
        if event.phase.contains(.mayBegin) || event.phase.contains(.began) || standalone {
            reset()
        }

        if case nil = owner {
            owner = chooseOwner(
                for: event,
                viewportCanConsume: viewportCanConsume,
                navigationIsAvailable: navigationIsAvailable
            )
        }

        let route: MediaScrollRoute = switch owner {
        case .viewport:
            .viewport
        case let .navigation(axis):
            navigationRoute(
                for: event,
                axis: axis,
                navigationIsAvailable: navigationIsAvailable
            )
        case .suppressed, nil:
            .suppress
        }

        if standalone || streamDidFinish(event) {
            reset()
        }
        return route
    }

    mutating func reset() {
        owner = nil
        navigationDistance = 0
        didNavigate = false
    }

    private func chooseOwner(
        for event: NSEvent,
        viewportCanConsume: (MediaScrollAxis, NSEvent) -> Bool,
        navigationIsAvailable: (NavigationSwipe) -> Bool
    ) -> Owner {
        guard event.momentumPhase.isEmpty,
              let axis = Self.dominantAxis(for: event),
              let direction = Self.direction(for: event, axis: axis)
        else { return .suppressed }
        if viewportCanConsume(axis, event) {
            return .viewport
        }
        let swipe = Self.swipe(axis: axis, direction: direction)
        return navigationIsAvailable(swipe) ? .navigation(axis) : .suppressed
    }

    private mutating func navigationRoute(
        for event: NSEvent,
        axis: MediaScrollAxis,
        navigationIsAvailable: (NavigationSwipe) -> Bool
    ) -> MediaScrollRoute {
        guard event.momentumPhase.isEmpty else { return .suppress }
        guard !didNavigate else { return .suppress }

        navigationDistance += Self.normalizedDelta(for: event, axis: axis)
        let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 56 : 1
        guard abs(navigationDistance) >= threshold else { return .suppress }
        didNavigate = true
        let direction: NavigationDirection = navigationDistance > 0 ? .next : .previous
        let swipe = Self.swipe(axis: axis, direction: direction)
        return navigationIsAvailable(swipe) ? .navigate(swipe) : .suppress
    }

    private static func dominantAxis(for event: NSEvent) -> MediaScrollAxis? {
        let horizontal = abs(event.scrollingDeltaX)
        let vertical = abs(event.scrollingDeltaY)
        guard horizontal > 0 || vertical > 0 else { return nil }
        return horizontal > vertical ? .horizontal : .vertical
    }

    private static func direction(
        for event: NSEvent,
        axis: MediaScrollAxis
    ) -> NavigationDirection? {
        let delta = normalizedDelta(for: event, axis: axis)
        guard delta != 0 else { return nil }
        return delta > 0 ? .next : .previous
    }

    private static func normalizedDelta(for event: NSEvent, axis: MediaScrollAxis) -> CGFloat {
        let directionFactor: CGFloat = event.isDirectionInvertedFromDevice ? -1 : 1
        let delta = axis == .horizontal ? event.scrollingDeltaX : event.scrollingDeltaY
        return delta * directionFactor
    }

    private static func swipe(
        axis: MediaScrollAxis,
        direction: NavigationDirection
    ) -> NavigationSwipe {
        switch axis {
        case .horizontal: .horizontal(direction)
        case .vertical: .vertical(direction)
        }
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
