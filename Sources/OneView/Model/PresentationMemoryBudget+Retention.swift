import Foundation

extension PresentationMemoryBudget {
    /// Compute the whole replacement before removing any useful entry.
    func victimsForAdmission(_ id: ArtifactID, cost: Int, retention: ArtifactRetention) -> [ArtifactID]? {
        guard cost <= limits.maximumRetainedBytes else { return nil }
        let occupied = retainedBytes - (entries[id]?.cost ?? 0)
        var needed = cost - (limits.maximumRetainedBytes - occupied)
        guard needed > 0 else { return [] }
        var victims: [ArtifactID] = []
        for (key, entry) in entries.sorted(by: artifactEvictionOrder) where key != id {
            guard entry.retention.rawValue <= retention.rawValue else { break }
            victims.append(key)
            needed -= entry.cost
            if needed <= 0 { return victims }
        }
        return nil
    }

    func removeEntries(_ ids: [ArtifactID]) -> [Eviction] {
        ids.compactMap { id in
            guard let entry = entries.removeValue(forKey: id) else { return nil }
            retainedBytes -= entry.cost
            return entry.evict
        }
    }

    func artifactEvictionOrder(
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
