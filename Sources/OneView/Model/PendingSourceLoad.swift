import Foundation

/// One exact in-flight result with independently cancellable waiters. The
/// source flight is retired when its final waiter leaves.
actor PendingSourceLoad<Value: Sendable> {
    typealias NoWaiters = @Sendable () async -> Void

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Value, Error>
    }

    private var result: Result<Value, Error>?
    private var waiters: [Waiter] = []
    private let onNoWaiters: NoWaiters

    init(onNoWaiters: @escaping NoWaiters) {
        self.onNoWaiters = onNoWaiters
    }

    var hasWaiters: Bool {
        !waiters.isEmpty
    }

    func value() async throws -> Value {
        try Task.checkCancellation()
        if let result { return try result.get() }

        let id = UUID()
        let source = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append(Waiter(id: id, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancel(waiterID: id) }
        }
        try Task.checkCancellation()
        return source
    }

    func resolve(_ result: Result<Value, Error>) {
        guard self.result == nil else { return }
        self.result = result
        let continuations = waiters.map(\.continuation)
        waiters.removeAll(keepingCapacity: false)
        continuations.forEach { $0.resume(with: result) }
    }

    private func cancel(waiterID: UUID) async {
        guard let index = waiters.firstIndex(where: { $0.id == waiterID }) else { return }
        let continuation = waiters.remove(at: index).continuation
        if waiters.isEmpty, result == nil {
            await onNoWaiters()
        }
        continuation.resume(throwing: CancellationError())
    }
}
