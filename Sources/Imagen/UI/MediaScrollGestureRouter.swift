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

/// Waits for a stable gesture intent, then gives the whole stream to either
/// the viewport or one navigation transition until momentum has finished.
struct MediaScrollGestureRouter {
    private enum Owner {
        case viewport
        case navigation
    }

    private var owner: Owner?
    private var gestureTracker = MediaGestureTracker()

    mutating func route(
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
        case .viewport:
            .viewport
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

    mutating func reset() {
        owner = nil
        gestureTracker.reset()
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
            owner = .viewport
            return .viewport
        }

        guard let intent = progress.intent(
            minimumDistance: progress.navigationThreshold
        ) else { return .suppress }
        if viewportCanConsume(intent) {
            owner = .viewport
            return .viewport
        }
        guard navigationIsAvailable(intent.swipe) else { return .suppress }
        owner = .navigation
        return .navigate(intent.swipe)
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
