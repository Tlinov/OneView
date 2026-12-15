import Foundation

struct SVGReadinessPolicy {
    let navigationTimeout: Duration
    let documentReadyTimeout: Duration

    static let production = Self(
        navigationTimeout: .seconds(8),
        // This is a failure boundary, not a presentation delay. A dense but
        // valid SVG may need more than two seconds for a cold WebContent frame;
        // successful documents still commit as soon as their receipt arrives.
        documentReadyTimeout: .seconds(4)
    )

    @MainActor
    func navigationDeadline(
        using clock: PresentationReadinessClock
    ) -> PresentationReadinessDeadline {
        clock.deadline(after: navigationTimeout)
    }

    @MainActor
    func documentReadyDeadline(
        using clock: PresentationReadinessClock
    ) -> PresentationReadinessDeadline {
        clock.deadline(after: documentReadyTimeout)
    }
}
