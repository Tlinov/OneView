import Foundation
@testable import OneView
import Testing

struct PresentationMemoryBudgetTests {
    @Test func evictsPassiveArtifactsBeforeWarmNeighbors() async {
        let budget = makeBudget(retained: 10)
        let recorder = ResourceEventRecorder()
        let owner = UUID()
        let passive = artifact(owner: owner, key: "passive")
        let neighbor = artifact(owner: owner, key: "neighbor")

        #expect(await budget.admitArtifact(passive, cost: 6, retention: .passive) {
            await recorder.record("passive")
        })
        #expect(await budget.admitArtifact(neighbor, cost: 6, retention: .neighbor) {
            await recorder.record("neighbor")
        })

        #expect(await recorder.values == ["passive"])
        #expect(await budget.snapshot() == .init(
            limits: .init(maximumRetainedBytes: 10, maximumTransientBytes: 100),
            retainedBytes: 6,
            reservedBytes: 0,
            artifacts: 1,
            reservations: 0,
            waitingReservations: 0,
            neighborArtifacts: 1,
            passiveArtifacts: 0
        ))
    }

    @Test func leastRecentlyUsedArtifactLeavesFirstWithinOneRetentionClass() async {
        let budget = makeBudget(retained: 8)
        let recorder = ResourceEventRecorder()
        let owner = UUID()
        let first = artifact(owner: owner, key: "first")
        let second = artifact(owner: owner, key: "second")
        let third = artifact(owner: owner, key: "third")

        _ = await budget.admitArtifact(first, cost: 4, retention: .neighbor) {
            await recorder.record("first")
        }
        _ = await budget.admitArtifact(second, cost: 4, retention: .neighbor) {
            await recorder.record("second")
        }
        await budget.touch(first)
        _ = await budget.admitArtifact(third, cost: 4, retention: .neighbor) {
            await recorder.record("third")
        }

        #expect(await recorder.values == ["second"])
    }

    @Test func rejectingAnOfferPreservesEveryUsefulArtifactAndItsEvictionCallback() async {
        let budget = makeBudget(retained: 100)
        let owner = UUID()
        let recorder = ResourceEventRecorder()
        let neighbor = artifact(owner: owner, key: "neighbor")
        let passive = artifact(owner: owner, key: "existing")
        let candidate = artifact(owner: owner, key: "candidate")
        #expect(await budget.admitArtifact(neighbor, cost: 80, retention: .neighbor) {
            await recorder.record("neighbor")
        })
        #expect(await budget.admitArtifact(passive, cost: 16, retention: .passive) {
            await recorder.record("existing")
        })
        let before = await budget.snapshot()
        let admitted = await budget.admitArtifact(candidate, cost: 32, retention: .passive) {
            await recorder.record("candidate")
        }
        #expect(!admitted)
        #expect(before.retainedBytes == 96)
        #expect(await budget.snapshot() == before)
        #expect(await recorder.values == ["candidate"])
        await budget.handleMemoryPressure()
        #expect(await recorder.values == ["candidate", "existing", "neighbor"])
    }

    @Test func oversizedArtifactRejectsItself() async {
        let budget = makeBudget(retained: 5)
        let recorder = ResourceEventRecorder()
        let id = artifact(owner: UUID(), key: "oversized")

        let survived = await budget.admitArtifact(id, cost: 6, retention: .passive) {
            await recorder.record("oversized")
        }

        #expect(!survived)
        #expect(await recorder.values == ["oversized"])
        #expect(await budget.snapshot().artifacts == 0)
    }

    @Test func memoryPressureDropsEveryRetainedArtifactOnlyOnce() async {
        let budget = makeBudget(retained: 100)
        let recorder = ResourceEventRecorder()
        let owner = UUID()
        for (key, retention) in [
            ("passive", PresentationMemoryBudget.ArtifactRetention.passive),
            ("neighbor", .neighbor),
        ] {
            _ = await budget.admitArtifact(
                artifact(owner: owner, key: key),
                cost: 10,
                retention: retention
            ) {
                await recorder.record(key)
            }
        }

        await budget.handleMemoryPressure()
        await budget.handleMemoryPressure()

        #expect(await recorder.values == ["passive", "neighbor"])
        #expect(await budget.snapshot().artifacts == 0)
    }

    @Test func retiringAnOwnerRemovesOnlyItsLedgerWithoutEvictionWork() async {
        let budget = makeBudget(retained: 100)
        let recorder = ResourceEventRecorder()
        let retiredOwner = UUID()
        let livingOwner = UUID()
        _ = await budget.admitArtifact(
            artifact(owner: retiredOwner, key: "retired"),
            cost: 10,
            retention: .neighbor
        ) {
            await recorder.record("retired")
        }
        _ = await budget.admitArtifact(
            artifact(owner: livingOwner, key: "living"),
            cost: 10,
            retention: .neighbor
        ) {
            await recorder.record("living")
        }

        await budget.retireOwner(retiredOwner)

        #expect(await recorder.values.isEmpty)
        #expect(await budget.snapshot().artifacts == 1)
        #expect(await budget.snapshot().retainedBytes == 10)
    }

    @Test func transientReservationsSerializeWorkAndReleaseCapacity() async throws {
        let budget = makeBudget(retained: 100, transient: 8)
        let gate = ReservationGate()
        let recorder = ResourceEventRecorder()
        let first = Task {
            try await budget.withReservation(cost: 8, priority: .visible) {
                await gate.markStarted()
                await gate.waitForRelease()
                await recorder.record("first")
            }
        }
        await gate.waitUntilStarted()
        let second = Task {
            try await budget.withReservation(cost: 8, priority: .visible) {
                await recorder.record("second")
            }
        }
        try await waitUntil { await budget.snapshot().waitingReservations == 1 }

        #expect(await recorder.values.isEmpty)
        await gate.release()
        try await first.value
        try await second.value

        #expect(await recorder.values == ["first", "second"])
        #expect(await budget.snapshot().reservedBytes == 0)
        #expect(await budget.snapshot().reservations == 0)
    }

    @Test func visibleReservationMovesAheadOfQueuedPrefetch() async throws {
        let budget = makeBudget(retained: 100, transient: 8)
        let gate = ReservationGate()
        let recorder = ResourceEventRecorder()
        let blocker = Task {
            try await budget.withReservation(cost: 8, priority: .visible) {
                await gate.markStarted()
                await gate.waitForRelease()
            }
        }
        await gate.waitUntilStarted()
        let prefetch = Task {
            try await budget.withReservation(cost: 8, priority: .prefetch) {
                await recorder.record("prefetch")
            }
        }
        let visible = Task {
            try await budget.withReservation(cost: 8, priority: .visible) {
                await recorder.record("visible")
            }
        }
        try await waitUntil { await budget.snapshot().waitingReservations == 2 }

        await gate.release()
        try await blocker.value
        try await visible.value
        try await prefetch.value

        #expect(await recorder.values == ["visible", "prefetch"])
    }

    @Test func cancelledQueuedReservationNeverConsumesCapacity() async throws {
        let budget = makeBudget(retained: 100, transient: 8)
        let gate = ReservationGate()
        let blocker = Task {
            try await budget.withReservation(cost: 8, priority: .visible) {
                await gate.markStarted()
                await gate.waitForRelease()
            }
        }
        await gate.waitUntilStarted()
        let queued = Task {
            try await budget.withReservation(cost: 8, priority: .prefetch) {}
        }
        try await waitUntil { await budget.snapshot().waitingReservations == 1 }

        queued.cancel()
        await #expect(throws: CancellationError.self) { try await queued.value }
        try await waitUntil { await budget.snapshot().waitingReservations == 0 }
        #expect(await budget.snapshot().reservedBytes == 8)

        await gate.release()
        try await blocker.value
    }

    @Test func memoryPressureCancelsQueuedPrefetchWithoutInterruptingVisibleWork() async throws {
        let budget = makeBudget(retained: 100, transient: 8)
        let gate = ReservationGate()
        let visible = Task {
            try await budget.withReservation(cost: 8, priority: .visible) {
                await gate.markStarted()
                await gate.waitForRelease()
            }
        }
        await gate.waitUntilStarted()
        let prefetch = Task {
            try await budget.withReservation(cost: 8, priority: .prefetch) {}
        }
        try await waitUntil { await budget.snapshot().waitingReservations == 1 }

        await budget.handleMemoryPressure()

        await #expect(throws: CancellationError.self) { try await prefetch.value }
        #expect(await budget.snapshot().reservations == 1)
        await gate.release()
        try await visible.value
    }

    @Test func memoryPressureCancelsRunningPrefetchAndReleasesItsReservation() async throws {
        let budget = makeBudget(retained: 100, transient: 8)
        let gate = CancellableReservationGate()
        let prefetch = Task {
            try await budget.withReservation(cost: 8, priority: .prefetch) {
                try await gate.run()
            }
        }
        await gate.waitUntilStarted()

        await budget.handleMemoryPressure()

        await #expect(throws: CancellationError.self) { try await prefetch.value }
        try await waitUntil { await budget.snapshot().reservations == 0 }
        #expect(await gate.wasCancelled)
        #expect(await budget.snapshot().reservedBytes == 0)
    }

    @Test func pressureEpochRejectsLateArtifactAdmissionFromCancelledWork() async throws {
        let budget = makeBudget(retained: 100)
        let gate = ReservationGate()
        let recorder = ResourceEventRecorder()
        let id = artifact(owner: UUID(), key: "late-prefetch")
        let work = Task {
            try await budget.withManagedWork(priority: .prefetch) { token in
                await gate.markStarted()
                await gate.waitForRelease()
                return await budget.admitArtifact(
                    id,
                    cost: 10,
                    retention: .neighbor,
                    workToken: token
                ) {
                    await recorder.record("evicted")
                }
            }
        }
        await gate.waitUntilStarted()

        await budget.handleMemoryPressure()
        await gate.release()

        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(await budget.snapshot().artifacts == 0)
        #expect(await recorder.values.isEmpty)
    }

    @Test func reservationLargerThanTransientLimitFailsBeforeRunning() async {
        let budget = makeBudget(retained: 100, transient: 8)
        let recorder = ResourceEventRecorder()

        await #expect(throws: PresentationMemoryError.transientLimitExceeded(
            requestedBytes: 9,
            maximumBytes: 8
        )) {
            try await budget.withReservation(cost: 9, priority: .visible) {
                await recorder.record("ran")
            }
        }

        #expect(await recorder.values.isEmpty)
    }

    private func makeBudget(
        retained: Int,
        transient: Int = 100
    ) -> PresentationMemoryBudget {
        PresentationMemoryBudget(
            maximumRetainedBytes: retained,
            maximumTransientBytes: transient
        )
    }

    private func artifact(
        owner: UUID,
        key: String
    ) -> PresentationMemoryBudget.ArtifactID {
        PresentationMemoryBudget.ArtifactID(owner: owner, key: key)
    }

    private func waitUntil(
        timeout: Duration = .seconds(1),
        _ condition: @escaping @Sendable () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while await !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await condition())
    }
}

private actor ResourceEventRecorder {
    private(set) var values: [String] = []

    func record(_ value: String) {
        values.append(value)
    }
}

private actor ReservationGate {
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func markStarted() {
        started = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
    }

    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func waitForRelease() async {
        guard !released else { return }
        await withCheckedContinuation { releaseWaiters.append($0) }
    }

    func release() {
        released = true
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters.removeAll()
    }
}

private actor CancellableReservationGate {
    private var started = false
    private var cancelled = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []

    var wasCancelled: Bool {
        cancelled
    }

    func run() async throws {
        started = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
        do {
            try await Task.sleep(for: .seconds(30))
        } catch {
            cancelled = true
            throw error
        }
    }

    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }
}
