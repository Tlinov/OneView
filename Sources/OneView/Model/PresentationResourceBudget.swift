@preconcurrency import Dispatch
import Foundation

/// One process-wide ledger for every explicit warm or passive presentation
/// artifact. Native engines keep ownership of their active surfaces; this
/// budget bounds the additional data OneView chooses to retain for speed.
actor PresentationResourceBudget {
    enum Retention: Int {
        case passive
        case neighbor
        case pending
        case active

        var isProtected: Bool {
            self == .pending || self == .active
        }
    }

    struct ArtifactID: Hashable {
        let owner: UUID
        let key: String
    }

    struct Snapshot: Equatable {
        let maximumBytes: Int
        let retainedBytes: Int
        let artifacts: Int
        let activeArtifacts: Int
        let pendingArtifacts: Int
        let neighborArtifacts: Int
        let passiveArtifacts: Int
    }

    typealias Eviction = @Sendable () async -> Void

    static let shared: PresentationResourceBudget = {
        let budget = PresentationResourceBudget(
            maximumBytes: PresentationResourceBudget.defaultMaximumBytes
        )
        Task { await budget.startMemoryPressureMonitoring() }
        return budget
    }()

    private struct Entry {
        let cost: Int
        var retention: Retention
        var accessSequence: UInt64
        let evict: Eviction
    }

    private static var defaultMaximumBytes: Int {
        let physicalMemory = ProcessInfo.processInfo.physicalMemory
        let adaptive = Int(min(physicalMemory / 16, UInt64(512 * 1024 * 1024)))
        return max(adaptive, 192 * 1024 * 1024)
    }

    private let maximumBytes: Int
    private var entries: [ArtifactID: Entry] = [:]
    private var retainedBytes = 0
    private var accessSequence: UInt64 = 0
    private var memoryPressureMonitor: PresentationMemoryPressureMonitor?

    init(maximumBytes: Int) {
        self.maximumBytes = max(maximumBytes, 1)
    }

    /// Returns false when the newly offered unprotected artifact was itself
    /// the least useful object and therefore did not survive admission.
    @discardableResult
    func admit(
        _ id: ArtifactID,
        cost: Int,
        retention: Retention,
        evict: @escaping Eviction
    ) async -> Bool {
        let cost = max(cost, 0)
        if let previous = entries.removeValue(forKey: id) {
            retainedBytes -= previous.cost
        }
        accessSequence &+= 1
        entries[id] = Entry(
            cost: cost,
            retention: retention,
            accessSequence: accessSequence,
            evict: evict
        )
        retainedBytes += cost

        let evictions = trimToBudget()
        for action in evictions.actions {
            await action()
        }
        return !evictions.removedIDs.contains(id)
    }

    func touch(_ id: ArtifactID) {
        guard var entry = entries[id] else { return }
        accessSequence &+= 1
        entry.accessSequence = accessSequence
        entries[id] = entry
    }

    func setRetention(_ retention: Retention, for id: ArtifactID) async {
        guard var entry = entries[id] else { return }
        accessSequence &+= 1
        entry.retention = retention
        entry.accessSequence = accessSequence
        entries[id] = entry
        for action in trimToBudget().actions {
            await action()
        }
    }

    func remove(_ id: ArtifactID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        retainedBytes -= entry.cost
    }

    /// An owner calls this as its last act. Its objects are already leaving
    /// memory, so retiring ledger entries must not invoke their callbacks.
    func retireOwner(_ owner: UUID) {
        for id in entries.keys where id.owner == owner {
            remove(id)
        }
    }

    func handleMemoryPressure() async {
        let evictions = entries
            .filter { !$0.value.retention.isProtected }
            .sorted(by: evictionOrder)
            .map(\.key)
        let actions = removeEntries(evictions)
        for action in actions {
            await action()
        }
    }

    func snapshot() -> Snapshot {
        Snapshot(
            maximumBytes: maximumBytes,
            retainedBytes: retainedBytes,
            artifacts: entries.count,
            activeArtifacts: count(.active),
            pendingArtifacts: count(.pending),
            neighborArtifacts: count(.neighbor),
            passiveArtifacts: count(.passive)
        )
    }

    private func startMemoryPressureMonitoring() {
        guard memoryPressureMonitor == nil else { return }
        memoryPressureMonitor = PresentationMemoryPressureMonitor { [weak self] in
            Task { await self?.handleMemoryPressure() }
        }
    }

    private func trimToBudget() -> (actions: [Eviction], removedIDs: Set<ArtifactID>) {
        guard retainedBytes > maximumBytes else { return ([], []) }
        var removedIDs: Set<ArtifactID> = []
        var actions: [Eviction] = []
        let candidates = entries
            .filter { !$0.value.retention.isProtected }
            .sorted(by: evictionOrder)
        for candidate in candidates where retainedBytes > maximumBytes {
            removedIDs.insert(candidate.key)
            actions.append(candidate.value.evict)
            retainedBytes -= candidate.value.cost
            entries[candidate.key] = nil
        }
        return (actions, removedIDs)
    }

    private func removeEntries(_ ids: [ArtifactID]) -> [Eviction] {
        ids.compactMap { id in
            guard let entry = entries.removeValue(forKey: id) else { return nil }
            retainedBytes -= entry.cost
            return entry.evict
        }
    }

    private func evictionOrder(
        _ lhs: Dictionary<ArtifactID, Entry>.Element,
        _ rhs: Dictionary<ArtifactID, Entry>.Element
    ) -> Bool {
        if lhs.value.retention.rawValue != rhs.value.retention.rawValue {
            return lhs.value.retention.rawValue < rhs.value.retention.rawValue
        }
        return lhs.value.accessSequence < rhs.value.accessSequence
    }

    private func count(_ retention: Retention) -> Int {
        entries.values.count(where: { $0.retention == retention })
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
