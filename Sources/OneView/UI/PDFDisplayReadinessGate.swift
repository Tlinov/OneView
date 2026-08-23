import Foundation

@MainActor
final class PDFDisplayReadinessGate {
    private struct Waiter {
        let revision: UInt64
        let continuation: CheckedContinuation<Void, Error>
        let timeoutTask: Task<Void, Never>
    }

    private var displayedRevision: UInt64 = 0
    private var waiters: [UUID: Waiter] = [:]

    func wait(for revision: UInt64, timeout: Duration) async throws {
        try Task.checkCancellation()
        if displayedRevision >= revision { return }

        let waiterID = UUID()
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    guard !Task.isCancelled else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    if displayedRevision >= revision {
                        continuation.resume()
                        return
                    }
                    let timeoutTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: max(timeout, .zero))
                        guard !Task.isCancelled else { return }
                        self?.resolve(
                            waiterID,
                            with: .failure(PresentationPreparationError.timedOut)
                        )
                    }
                    waiters[waiterID] = Waiter(
                        revision: revision,
                        continuation: continuation,
                        timeoutTask: timeoutTask
                    )
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.resolve(waiterID, with: .failure(CancellationError()))
                }
            }
        } catch {
            try Task.checkCancellation()
            throw error
        }
        try Task.checkCancellation()
    }

    func acceptDisplay(revision: UInt64) {
        displayedRevision = max(displayedRevision, revision)
        let completed = waiters.compactMap { id, waiter in
            waiter.revision <= displayedRevision ? id : nil
        }
        for id in completed {
            resolve(id, with: .success(()))
        }
    }

    func cancelAll() {
        for id in Array(waiters.keys) {
            resolve(id, with: .failure(CancellationError()))
        }
    }

    private func resolve(_ id: UUID, with result: Result<Void, Error>) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.timeoutTask.cancel()
        waiter.continuation.resume(with: result)
    }
}
