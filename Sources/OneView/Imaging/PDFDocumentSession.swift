import Foundation

final class PDFDocumentSession: @unchecked Sendable {
    let id = UUID()
    let pendingLoad = PDFPendingLoad()
}

final class PDFDocumentEntry: Sendable {
    let document: PDFKitSerialDocument
    let renderGate = PDFRenderGate()

    init(document: PDFKitSerialDocument) {
        self.document = document
    }

    deinit {
        document.retire()
    }
}

actor PDFPendingLoad {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<PDFDocumentEntry, Error>
    }

    private var result: Result<PDFDocumentEntry, Error>?
    private var waiters: [Waiter] = []

    func value() async throws -> PDFDocumentEntry {
        try Task.checkCancellation()
        if let result { return try result.get() }

        let id = UUID()
        let entry = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append(Waiter(id: id, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancel(waiterID: id) }
        }
        try Task.checkCancellation()
        return entry
    }

    func resolve(_ result: Result<PDFDocumentEntry, Error>) {
        guard self.result == nil else { return }
        self.result = result
        let continuations = waiters.map(\.continuation)
        waiters.removeAll(keepingCapacity: false)
        switch result {
        case let .success(entry):
            continuations.forEach { $0.resume(returning: entry) }
        case let .failure(error):
            continuations.forEach { $0.resume(throwing: error) }
        }
    }

    private func cancel(waiterID: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == waiterID }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}
