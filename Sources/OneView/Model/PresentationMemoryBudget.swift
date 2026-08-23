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
        case visible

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
        fileprivate let id: UUID
        fileprivate let pressureEpoch: UInt64
        fileprivate let priority: WorkPriority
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

    private struct ArtifactEntry {
        let cost: Int
        let retention: ArtifactRetention
        var accessSequence: UInt64
        let evict: Eviction
    }

    private struct ReservationWaiter {
        let id: UUID
        let cost: Int
        let priority: WorkPriority
        let sequence: UInt64
        let continuation: CheckedContinuation<UUID, Error>
    }

    private struct ReservationEntry {
        let cost: Int
        let priority: WorkPriority
        var cancellation: (@Sendable () -> Void)?
        var cancellationRequested = false
    }

    private struct ManagedWorkEntry {
        let pressureEpoch: UInt64
        let priority: WorkPriority
        let cancel: @Sendable () -> Void
    }

    private let limits: Limits
    private var entries: [ArtifactID: ArtifactEntry] = [:]
    private var retainedBytes = 0
    private var reservations: [UUID: ReservationEntry] = [:]
    private var reservedBytes = 0
    private var waiters: [UUID: ReservationWaiter] = [:]
    private var accessSequence: UInt64 = 0
    private var reservationSequence: UInt64 = 0
    private var pressureEpoch: UInt64 = 0
    private var managedWork: [UUID: ManagedWorkEntry] = [:]
    private var pressureReleases: [UUID: PressureRelease] = [:]
    private var memoryPressureMonitor: PresentationMemoryPressureMonitor?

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
        evict: @escaping Eviction
    ) async -> Bool {
        if let workToken, !allowsArtifactAdmission(for: workToken) {
            return false
        }
        let cost = max(cost, 0)
        if let previous = entries.removeValue(forKey: id) {
            retainedBytes -= previous.cost
        }
        accessSequence &+= 1
        entries[id] = ArtifactEntry(
            cost: cost,
            retention: retention,
            accessSequence: accessSequence,
            evict: evict
        )
        retainedBytes += cost

        let evictions = trimRetainedArtifactsToBudget()
        for action in evictions.actions {
            await action()
        }
        return !evictions.removedIDs.contains(id)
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
            .filter { $0.priority != .visible }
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

private extension PresentationMemoryBudget {
    func allowsArtifactAdmission(for token: WorkToken) -> Bool {
        guard let entry = managedWork[token.id],
              entry.pressureEpoch == token.pressureEpoch,
              entry.priority == token.priority
        else { return false }
        return token.priority == .visible || token.pressureEpoch == pressureEpoch
    }

    func cancelManagedWork(_ id: UUID) {
        guard let entry = managedWork.removeValue(forKey: id) else { return }
        entry.cancel()
    }

    func cancelNonVisibleManagedWork() -> [@Sendable () -> Void] {
        var cancellations: [@Sendable () -> Void] = []
        for id in Array(managedWork.keys) {
            guard let entry = managedWork[id], entry.priority != .visible else {
                continue
            }
            managedWork[id] = nil
            cancellations.append(entry.cancel)
        }
        return cancellations
    }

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

    func trimRetainedArtifactsToBudget() -> (actions: [Eviction], removedIDs: Set<ArtifactID>) {
        guard retainedBytes > limits.maximumRetainedBytes else { return ([], []) }
        var removedIDs: Set<ArtifactID> = []
        var actions: [Eviction] = []
        let candidates = entries.sorted(by: artifactEvictionOrder)
        for candidate in candidates where retainedBytes > limits.maximumRetainedBytes {
            removedIDs.insert(candidate.key)
            actions.append(candidate.value.evict)
            retainedBytes -= candidate.value.cost
            entries[candidate.key] = nil
        }
        return (actions, removedIDs)
    }

    func removeEntries(_ ids: [ArtifactID]) -> [Eviction] {
        ids.compactMap { id in
            guard let entry = entries.removeValue(forKey: id) else { return nil }
            retainedBytes -= entry.cost
            return entry.evict
        }
    }

    private func artifactEvictionOrder(
        _ lhs: Dictionary<ArtifactID, ArtifactEntry>.Element,
        _ rhs: Dictionary<ArtifactID, ArtifactEntry>.Element
    ) -> Bool {
        if lhs.value.retention.rawValue != rhs.value.retention.rawValue {
            return lhs.value.retention.rawValue < rhs.value.retention.rawValue
        }
        return lhs.value.accessSequence < rhs.value.accessSequence
    }

    func count(_ retention: ArtifactRetention) -> Int {
        entries.values.count(where: { $0.retention == retention })
    }
}

enum PresentationMemoryError: LocalizedError, Equatable {
    case transientLimitExceeded(requestedBytes: Int, maximumBytes: Int)

    var errorDescription: String? {
        switch self {
        case let .transientLimitExceeded(requestedBytes, maximumBytes):
            OneViewL10n.string(
                "error.memory_reservation",
                Int64(requestedBytes),
                Int64(maximumBytes)
            )
        }
    }
}

private final class PresentationMemoryPressureMonitor: @unchecked Sendable {
    private let source: DispatchSourceMemoryPressure

    init(handler: @escaping @Sendable () -> Void) {
        source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .global(qos: .utility)
        )
        source.setEventHandler(handler: handler)
        source.resume()
    }

    deinit {
        source.cancel()
    }
}
