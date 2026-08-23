@MainActor
final class WebKitCallbackValue<Value> {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}

@MainActor
final class WebKitCallbackGate<Value: Sendable> {
    typealias Completion = @MainActor (Result<Value, Error>) -> Void

    private var continuation: CheckedContinuation<Value, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var terminalResult: Result<Value, Error>?

    func wait(timeout: Duration) async throws -> Value {
        try await value(timeout: timeout) { _ in }
    }

    func value(
        timeout: Duration,
        start: (@escaping Completion) -> Void
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            if let terminalResult {
                continuation.resume(with: terminalResult)
                return
            }
            self.continuation = continuation
            timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: max(timeout, .zero))
                guard !Task.isCancelled else { return }
                self?.resolve(.failure(PresentationPreparationError.timedOut))
            }
            start { [weak self] result in
                self?.resolve(result)
            }
        }
    }

    func cancel() {
        resolve(.failure(CancellationError()))
    }

    func resolve(_ result: Result<Value, Error>) {
        guard terminalResult == nil else { return }
        terminalResult = result
        timeoutTask?.cancel()
        timeoutTask = nil
        continuation?.resume(with: result)
        continuation = nil
    }
}
