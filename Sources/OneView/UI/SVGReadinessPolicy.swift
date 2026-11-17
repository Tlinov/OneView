import Foundation

struct SVGReadinessPolicy {
    let navigationTimeout: Duration
    let firstFrameTimeout: Duration
    let zoomTimeout: Duration
    let rollbackTimeout: Duration

    static let production = Self(
        navigationTimeout: .seconds(8),
        firstFrameTimeout: .seconds(4),
        zoomTimeout: .milliseconds(750),
        rollbackTimeout: .milliseconds(750)
    )

    @MainActor
    func navigationDeadline(
        using clock: PresentationReadinessClock
    ) -> PresentationReadinessDeadline {
        clock.deadline(after: navigationTimeout)
    }

    @MainActor
    func firstFrameDeadline(
        using clock: PresentationReadinessClock
    ) -> PresentationReadinessDeadline {
        clock.deadline(after: firstFrameTimeout)
    }

    @MainActor
    func zoomDeadline(
        using clock: PresentationReadinessClock
    ) -> PresentationReadinessDeadline {
        clock.deadline(after: zoomTimeout)
    }

    @MainActor
    func rollbackDeadline(
        using clock: PresentationReadinessClock
    ) -> PresentationReadinessDeadline {
        clock.deadline(after: rollbackTimeout)
    }
}
