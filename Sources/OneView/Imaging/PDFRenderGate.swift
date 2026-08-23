import Foundation

actor PDFRenderGate {
    private struct Waiter {
        let id: UUID
        let priority: TaskPriority
        let continuation: CheckedContinuation<Void, Error>
    }

    private var isHeld = false
    private var waiters: [Waiter] = []

    func acquire(priority: TaskPriority) async throws {
        try Task.checkCancellation()
        guard isHeld else {
            isHeld = true
            return
        }

        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append(Waiter(id: id, priority: priority, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancel(waiterID: id) }
        }
        do {
            try Task.checkCancellation()
        } catch {
            release()
            throw error
        }
    }

    /// Видимая страница не ждёт хвост prefetch-миниатюр: ворота будят
    /// самого приоритетного ожидателя, а не самого раннего.
    func release() {
        guard !waiters.isEmpty else {
            isHeld = false
            return
        }
        let next = waiters.enumerated().max { first, second in
            first.element.priority.rawValue < second.element.priority.rawValue
        }
        guard let next else {
            isHeld = false
            return
        }
        waiters.remove(at: next.offset).continuation.resume()
    }

    private func cancel(waiterID: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == waiterID }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}
