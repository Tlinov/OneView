import Foundation

extension PresentationMemoryBudget {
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
