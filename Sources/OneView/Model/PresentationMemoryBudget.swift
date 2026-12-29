@preconcurrency import Dispatch
import Foundation

/// One process-wide owner for memory that OneView can measure and control.
///
/// Native engines own the opaque memory of their active surfaces. This actor
/// instead bounds two concrete things: retained artifacts and the estimated
/// temporary working set of preparation work.
actor PresentationMemoryBudget {
    enum ArtifactRetention: Int {
        case passive
        case neighbor
    }

    enum WorkPriority: Int {
        case passive
        case prefetch
        case requestedPreview
        case visible

        var finishesUnderPressure: Bool {
            self == .visible || self == .requestedPreview
        }

        init(previewPriority: TaskPriority) {
            self = previewPriority >= .userInitiated ? .requestedPreview : .passive
        }

        init(taskPriority: TaskPriority) {
            if taskPriority >= .userInitiated {
                self = .visible
            } else if taskPriority >= .utility {
                self = .prefetch
            } else {
                self = .passive
            }
        }
    }

    struct Limits: Equatable {
        let maximumRetainedBytes: Int
        let maximumTransientBytes: Int

        static var current: Limits {
            let physicalMemory = ProcessInfo.processInfo.physicalMemory
            let retained = Int(min(physicalMemory / 16, UInt64(512 * Self.mebibyte)))
            let transient = Int(min(physicalMemory / 8, UInt64(1024 * Self.mebibyte)))
            return Limits(
                maximumRetainedBytes: max(retained, 192 * Self.mebibyte),
                maximumTransientBytes: max(transient, 512 * Self.mebibyte)
            )
        }

        init(maximumRetainedBytes: Int, maximumTransientBytes: Int) {
            self.maximumRetainedBytes = max(maximumRetainedBytes, 1)
            self.maximumTransientBytes = max(maximumTransientBytes, 1)
        }

        private static let mebibyte = 1024 * 1024
    }

    struct ArtifactID: Hashable {
        let owner: UUID
        let key: String
    }

    /// Identity of one preparation lifetime owned by this budget.
    ///
    /// The epoch makes a pressure event a hard boundary: work that began
    /// before that boundary cannot publish a retained artifact afterwards.
    struct WorkToken: Hashable {
        let id: UUID
        let pressureEpoch: UInt64
        let priority: WorkPriority
    }

    struct Snapshot: Equatable {
        let limits: Limits
        let retainedBytes: Int
        let reservedBytes: Int
        let artifacts: Int
        let reservations: Int
        let waitingReservations: Int
        let neighborArtifacts: Int
        let passiveArtifacts: Int
    }

    typealias Eviction = @Sendable () async -> Void
    typealias PressureRelease = @Sendable () async -> Void

    static let shared: PresentationMemoryBudget = {
        let budget = PresentationMemoryBudget(limits: .current)
        Task { await budget.startMemoryPressureMonitoring() }
        return budget
    }()

    struct ArtifactEntry {
        let cost: Int
        let retention: ArtifactRetention
        var accessSequence: UInt64
        let evict: Eviction
    }

    struct ReservationWaiter {
        let id: UUID
        let cost: Int
        let demand: SourceDemand?
        var priority: WorkPriority
        let sequence: UInt64
        let continuation: CheckedContinuation<UUID, Error>
    }

    struct ReservationEntry {
        let cost: Int
        let demand: SourceDemand?
        var priority: WorkPriority
        var cancellation: (@Sendable () -> Void)?
        var cancellationRequested = false
    }

    struct ManagedWorkEntry {
        let pressureEpoch: UInt64
        let priority: WorkPriority
        let cancel: @Sendable () -> Void
    }

    let limits: Limits
    var entries: [ArtifactID: ArtifactEntry] = [:]
    var retainedBytes = 0
    var reservations: [UUID: ReservationEntry] = [:]
    var reservedBytes = 0
    var waiters: [UUID: ReservationWaiter] = [:]
    var accessSequence: UInt64 = 0
    var reservationSequence: UInt64 = 0
    var pressureEpoch: UInt64 = 0
    var managedWork: [UUID: ManagedWorkEntry] = [:]
    var pressureReleases: [UUID: PressureRelease] = [:]
    var memoryPressureMonitor: PresentationMemoryPressureMonitor?

    init(limits: Limits) {
        self.limits = limits
    }

    init(maximumRetainedBytes: Int, maximumTransientBytes: Int) {
        self.init(limits: Limits(
            maximumRetainedBytes: maximumRetainedBytes,
            maximumTransientBytes: maximumTransientBytes
        ))
    }

    /// Returns false when the offered artifact is itself the least useful
    /// retained object and does not survive admission.
    @discardableResult
    func admitArtifact(
        _ id: ArtifactID,
        cost: Int,
        retention: ArtifactRetention,
        workToken: WorkToken? = nil,
        pressureEpoch: UInt64? = nil,
        evict: @escaping Eviction
    ) async -> Bool {
        if let pressureEpoch, pressureEpoch != self.pressureEpoch { return false }
        if let workToken, !allowsArtifactAdmission(for: workToken) {
            return false
        }
        let cost = max(cost, 0)
        guard let victims = victimsForAdmission(id, cost: cost, retention: retention) else {
            await evict()
            return false
        }
        let actions = removeEntries(victims)
        removeArtifact(id)
        accessSequence &+= 1
        entries[id] = ArtifactEntry(
            cost: cost,
            retention: retention,
            accessSequence: accessSequence,
            evict: evict
        )
        retainedBytes += cost

        for action in actions {
            await action()
        }
        return entries[id] != nil
    }

    /// Owns the complete lifetime of non-visible preparation, including work
    /// that happens before its first byte reservation. Memory pressure can
    /// therefore cancel resolution and invalidate every later admission from
    /// that same lifetime.
    func withManagedWork<Value: Sendable>(
        priority: WorkPriority,
        operation: @escaping @Sendable (WorkToken) async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let token = WorkToken(
            id: UUID(),
            pressureEpoch: pressureEpoch,
            priority: priority
        )
        let worker = Task(priority: Task.currentPriority) {
            let value = try await operation(token)
            try Task.checkCancellation()
            return value
        }
        managedWork[token.id] = ManagedWorkEntry(
            pressureEpoch: token.pressureEpoch,
            priority: priority,
            cancel: { worker.cancel() }
        )

        return try await withTaskCancellationHandler {
            do {
                let value = try await worker.value
                guard allowsArtifactAdmission(for: token) else {
                    managedWork[token.id] = nil
                    throw CancellationError()
                }
                managedWork[token.id] = nil
                return value
            } catch {
                worker.cancel()
                managedWork[token.id] = nil
                throw error
            }
        } onCancel: {
            worker.cancel()
            Task { await self.cancelManagedWork(token.id) }
        }
    }

    func touch(_ id: ArtifactID) {
        guard var entry = entries[id] else { return }
        accessSequence &+= 1
        entry.accessSequence = accessSequence
        entries[id] = entry
    }

    /// Opaque native sources are lifecycle-bounded rather than byte-counted.
    /// Their owners register only the release action that belongs to the
    /// process-wide pressure boundary; no artifact or invented byte charge is
    /// added to this budget.
    func registerPressureRelease(
        owner: UUID,
        release: @escaping PressureRelease
    ) {
        pressureReleases[owner] = release
    }

    func removePressureRelease(owner: UUID) {
        pressureReleases[owner] = nil
    }

    func permitsRetainedPublication(for token: WorkToken) -> Bool {
        allowsArtifactAdmission(for: token)
    }

    func removeArtifact(_ id: ArtifactID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        retainedBytes -= entry.cost
    }

    /// An owner calls this as its last act. Its objects are already leaving
    /// memory, so retiring ledger entries must not invoke their callbacks.
    func retireOwner(_ owner: UUID) {
        for id in entries.keys where id.owner == owner {
            removeArtifact(id)
        }
    }

    /// Runs an operation while its estimated temporary working set is reserved.
    /// Cancellation while queued removes the request without consuming capacity.
    func withReservation<Value: Sendable>(
        cost: Int,
        priority: WorkPriority,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let reservationID = try await acquireReservation(cost: cost, priority: priority)
        let worker = Task {
            let value = try await operation()
            try Task.checkCancellation()
            return value
        }
        registerCancellation(for: reservationID) {
            worker.cancel()
        }
        do {
            try Task.checkCancellation()
            let value = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
            releaseReservation(reservationID)
            return value
        } catch {
            worker.cancel()
            releaseReservation(reservationID)
            throw error
        }
    }

    func handleMemoryPressure() async {
        pressureEpoch &+= 1
        let artifactIDs = entries
            .sorted(by: artifactEvictionOrder)
            .map(\.key)
        let actions = removeEntries(artifactIDs)
        let cancelledWaiters = waiters.values
            .filter { !$0.priority.finishesUnderPressure }
            .map(\.id)
        let continuations = cancelledWaiters.compactMap { waiters.removeValue(forKey: $0)?.continuation }
        let reservationCancellations = requestNonVisibleReservationCancellation()
        let workCancellations = cancelNonVisibleManagedWork()
        let opaqueReleases = Array(pressureReleases.values)
        reservationCancellations.forEach { $0() }
        workCancellations.forEach { $0() }
        continuations.forEach { $0.resume(throwing: CancellationError()) }
        for action in actions {
            await action()
        }
        for release in opaqueReleases {
            await release()
        }
    }

    func snapshot() -> Snapshot {
        Snapshot(
            limits: limits,
            retainedBytes: retainedBytes,
            reservedBytes: reservedBytes,
            artifacts: entries.count,
            reservations: reservations.count,
            waitingReservations: waiters.count,
            neighborArtifacts: count(.neighbor),
            passiveArtifacts: count(.passive)
        )
    }

    func startMemoryPressureMonitoring() {
        guard memoryPressureMonitor == nil else { return }
        memoryPressureMonitor = PresentationMemoryPressureMonitor { [weak self] in
            Task { await self?.handleMemoryPressure() }
        }
    }
}
