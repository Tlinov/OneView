import Foundation

actor RasterDecodePendingResult {
    private enum State {
        case pending([UUID: CheckedContinuation<RasterDecode, Error>])
        case resolved(Result<RasterDecode, Error>)
    }

    private var state: State = .pending([:])

    func value(for consumerID: UUID) async throws -> RasterDecode {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                switch state {
                case var .pending(waiters):
                    waiters[consumerID] = continuation
                    state = .pending(waiters)
                case let .resolved(result):
                    continuation.resume(with: result)
                }
            }
        } onCancel: {
            Task { await self.cancel(consumerID) }
        }
    }

    func resolve(_ result: Result<RasterDecode, Error>) {
        guard case let .pending(waiters) = state else { return }
        state = .resolved(result)
        for continuation in waiters.values {
            continuation.resume(with: result)
        }
    }

    private func cancel(_ consumerID: UUID) {
        guard case var .pending(waiters) = state,
              let continuation = waiters.removeValue(forKey: consumerID)
        else { return }
        state = .pending(waiters)
        continuation.resume(throwing: CancellationError())
    }
}
