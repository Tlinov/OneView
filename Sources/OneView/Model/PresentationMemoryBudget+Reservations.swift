import Foundation
import Synchronization

/// Follows one source flight through reservations, including retries. The
/// reservation can be queued before the interactive reader arrives.
final class SourceDemand: Sendable {
    @TaskLocal static var current: SourceDemand?
    private let visible = Mutex(false)
    var isVisible: Bool {
        visible.withLock { $0 }
    }

    func promote() {
        visible.withLock { $0 = true }
    }
}

extension PresentationMemoryBudget {
    func acquireReservation(cost: Int, priority: WorkPriority) async throws -> UUID {
        try Task.checkCancellation()
        let demand = SourceDemand.current
        let priority: WorkPriority = demand?.isVisible == true ? .visible : priority
        let cost = max(cost, 0)
        guard cost <= limits.maximumTransientBytes else {
            throw PresentationMemoryError.transientLimitExceeded(
                requestedBytes: cost,
                maximumBytes: limits.maximumTransientBytes
            )
        }

        if waiters.isEmpty, reservedBytes + cost <= limits.maximumTransientBytes {
            return installReservation(cost: cost, demand: demand, priority: priority)
        }

        let waiterID = UUID()
        reservationSequence &+= 1
        let sequence = reservationSequence
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters[waiterID] = ReservationWaiter(
                    id: waiterID,
                    cost: cost,
                    demand: demand,
                    priority: priority,
                    sequence: sequence,
                    continuation: continuation
                )
                grantWaitingReservations()
            }
        } onCancel: {
            Task { await self.cancelWaiter(waiterID) }
        }
    }

    func promoteReservations(for demand: SourceDemand) {
        for (id, waiter) in waiters where waiter.demand === demand {
            waiters[id]?.priority = .visible
        }
        for (id, entry) in reservations where entry.demand === demand {
            reservations[id]?.priority = .visible
        }
        grantWaitingReservations()
    }

    func installReservation(cost: Int, demand: SourceDemand?, priority: WorkPriority) -> UUID {
        let id = UUID()
        reservations[id] = ReservationEntry(
            cost: cost,
            demand: demand,
            priority: priority
        )
        reservedBytes += cost
        return id
    }

    func registerCancellation(
        for id: UUID,
        cancellation: @escaping @Sendable () -> Void
    ) {
        guard var reservation = reservations[id] else {
            cancellation()
            return
        }
        reservation.cancellation = cancellation
        let cancellationRequested = reservation.cancellationRequested
        reservations[id] = reservation
        if cancellationRequested {
            cancellation()
        }
    }

    func releaseReservation(_ id: UUID) {
        guard let reservation = reservations.removeValue(forKey: id) else { return }
        reservedBytes -= reservation.cost
        grantWaitingReservations()
    }

    func cancelWaiter(_ id: UUID) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.continuation.resume(throwing: CancellationError())
        grantWaitingReservations()
    }

    func grantWaitingReservations() {
        while let waiter = nextWaiter() {
            guard reservedBytes + waiter.cost <= limits.maximumTransientBytes else { return }
            waiters[waiter.id] = nil
            waiter.continuation.resume(returning: installReservation(
                cost: waiter.cost,
                demand: waiter.demand,
                priority: waiter.priority
            ))
        }
    }

    func requestNonVisibleReservationCancellation() -> [@Sendable () -> Void] {
        var cancellations: [@Sendable () -> Void] = []
        for id in reservations.keys {
            guard var reservation = reservations[id], !reservation.priority.finishesUnderPressure else {
                continue
            }
            reservation.cancellationRequested = true
            if let cancellation = reservation.cancellation {
                cancellations.append(cancellation)
            }
            reservations[id] = reservation
        }
        return cancellations
    }

    private func nextWaiter() -> ReservationWaiter? {
        waiters.values.min { lhs, rhs in
            if lhs.priority.rawValue != rhs.priority.rawValue {
                return lhs.priority.rawValue > rhs.priority.rawValue
            }
            return lhs.sequence < rhs.sequence
        }
    }
}
