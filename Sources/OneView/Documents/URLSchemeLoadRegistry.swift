import Foundation

final class URLSchemeLoadRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var loads: [ObjectIdentifier: URLSchemeLoad] = [:]

    func register(_ load: URLSchemeLoad, for taskID: ObjectIdentifier) {
        lock.withLock { loads[taskID] = load }
    }

    func cancel(taskID: ObjectIdentifier) {
        lock.withLock { loads.removeValue(forKey: taskID) }?.cancel()
    }

    func cancelAll() {
        let registered = lock.withLock {
            let registered = Array(loads.values)
            loads.removeAll()
            return registered
        }
        for load in registered {
            load.cancel()
        }
    }

    func contains(_ load: URLSchemeLoad, for taskID: ObjectIdentifier) -> Bool {
        lock.withLock { loads[taskID] === load }
    }

    func remove(_ load: URLSchemeLoad, for taskID: ObjectIdentifier?) {
        guard let taskID else { return }
        lock.withLock {
            guard loads[taskID] === load else { return }
            loads.removeValue(forKey: taskID)
        }
    }
}
