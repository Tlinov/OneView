import Synchronization

/// One worker per preparation. Its last cancelling consumer stops it synchronously,
/// then waits for it to leave the native surface before the owner can discard it.
@MainActor
final class SharedPresentationWork<Output: Sendable> {
    private let worker: Task<Output, Error>
    private let consumers = Mutex(0)

    init(_ operation: @escaping @MainActor () async throws -> Output) {
        worker = Task {
            try Task.checkCancellation()
            return try await operation()
        }
    }

    var isCancelled: Bool {
        worker.isCancelled
    }

    func value() async throws -> Output {
        consumers.withLock { $0 += 1 }
        // Every live consumer waits until the same task has finished. Only
        // cancellations can reduce the count before the worker returns.
        let result = await withTaskCancellationHandler {
            await worker.result
        } onCancel: { [self] in
            let last = consumers.withLock {
                $0 -= 1
                return $0 == 0
            }
            if last { worker.cancel() }
        }
        try Task.checkCancellation()
        return try result.get()
    }

    func cancel() {
        worker.cancel()
    }
}
