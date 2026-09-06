import Foundation

struct SVGReadinessPolicy {
    let navigationTimeout: Duration
    let documentReadyTimeout: Duration

    static let production = Self(
        navigationTimeout: .seconds(8),
        documentReadyTimeout: .seconds(2)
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
