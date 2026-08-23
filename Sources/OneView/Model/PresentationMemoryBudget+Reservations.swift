import Foundation

extension PresentationMemoryBudget {
    func acquireReservation(cost: Int, priority: WorkPriority) async throws -> UUID {
        try Task.checkCancellation()
        let cost = max(cost, 0)
        guard cost <= limits.maximumTransientBytes else {
            throw PresentationMemoryError.transientLimitExceeded(
                requestedBytes: cost,
                maximumBytes: limits.maximumTransientBytes
            )
        }

        if waiters.isEmpty, reservedBytes + cost <= limits.maximumTransientBytes {
            return installReservation(cost: cost, priority: priority)
        }

        let waiterID = UUID()
        reservationSequence &+= 1
        let sequence = reservationSequence
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters[waiterID] = ReservationWaiter(
                    id: waiterID,
                    cost: cost,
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

    func installReservation(cost: Int, priority: WorkPriority) -> UUID {
        let id = UUID()
        reservations[id] = ReservationEntry(
            cost: cost,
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
                priority: waiter.priority
            ))
        }
    }

    func requestNonVisibleReservationCancellation() -> [@Sendable () -> Void] {
        var cancellations: [@Sendable () -> Void] = []
        for id in reservations.keys {
            guard var reservation = reservations[id], reservation.priority != .visible else {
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
        waiters.values.sorted { lhs, rhs in
            if lhs.priority.rawValue != rhs.priority.rawValue {
                return lhs.priority.rawValue > rhs.priority.rawValue
            }
            return lhs.sequence < rhs.sequence
        }.first
    }
}
