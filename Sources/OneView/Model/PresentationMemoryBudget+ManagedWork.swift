import Foundation

extension PresentationMemoryBudget {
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
}
