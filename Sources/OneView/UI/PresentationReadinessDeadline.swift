import Foundation

/// Supplies monotonic time to presentation readiness phases.
///
/// Production reads `ContinuousClock`. Tests can move the same instant
/// deterministically, which proves that nested probes consume one phase budget
/// instead of receiving a fresh timeout after every callback.
@MainActor
struct PresentationReadinessClock {
    private let readNow: @MainActor () -> ContinuousClock.Instant

    init(readNow: @escaping @MainActor () -> ContinuousClock.Instant) {
        self.readNow = readNow
    }

    static let continuous = Self {
        ContinuousClock().now
    }

    func deadline(after timeout: Duration) -> PresentationReadinessDeadline {
        let now = readNow()
        return PresentationReadinessDeadline(
            expiresAt: now.advanced(by: max(timeout, .zero)),
            readNow: readNow
        )
    }
}

/// One absolute monotonic boundary for one semantic readiness phase.
///
/// Every nested WebKit or bridge probe asks this value for the remaining time
/// immediately before it starts. Reading the deadline never extends it.
@MainActor
struct PresentationReadinessDeadline {
    private let expiresAt: ContinuousClock.Instant
    private let readNow: @MainActor () -> ContinuousClock.Instant

    fileprivate init(
        expiresAt: ContinuousClock.Instant,
        readNow: @escaping @MainActor () -> ContinuousClock.Instant
    ) {
        self.expiresAt = expiresAt
        self.readNow = readNow
    }

    func remaining() throws -> Duration {
        try remaining(timedOutAs: PresentationPreparationError.timedOut)
    }

    func check() throws {
        _ = try remaining()
    }

    func check(timedOutAs failure: any Error) throws {
        _ = try remaining(timedOutAs: failure)
    }

    func remaining(timedOutAs failure: any Error) throws -> Duration {
        let duration = readNow().duration(to: expiresAt)
        guard duration > .zero else { throw failure }
        return duration
    }
}
