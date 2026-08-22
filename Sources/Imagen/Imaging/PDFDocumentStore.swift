import Foundation
import PDFKit

/// Один распарсенный PDF живёт под отпечатком содержимого и переиспользуется
/// на все страницы и размеры. Холодная загрузка коалесцируется, а отменённые
/// ожидатели освобождаются сразу, не прерывая общий parse для живых потребителей.
final class PDFDocumentStore: @unchecked Sendable {
    typealias DocumentLoader = @Sendable (URL) -> PDFDocument?

    private let lock = NSLock()
    private let cache = NSCache<NSString, PDFDocumentEntry>()
    private let documentLoader: DocumentLoader
    private var pendingLoads: [String: PDFPendingLoad] = [:]
    private var completedLoads = 0

    init(
        countLimit: Int = 4,
        documentLoader: @escaping DocumentLoader = { PDFDocument(url: $0) }
    ) {
        cache.countLimit = countLimit
        self.documentLoader = documentLoader
    }

    var documentLoads: Int {
        lock.lock()
        defer { lock.unlock() }
        return completedLoads
    }

    func render<T>(
        _ url: URL,
        priority: TaskPriority = Task.currentPriority,
        _ body: (PDFDocument) throws -> T
    ) async throws -> T {
        let entry = try await entry(for: url)
        try await entry.renderGate.acquire(priority: priority)
        do {
            try Task.checkCancellation()
            let result = try body(entry.document)
            try Task.checkCancellation()
            await entry.renderGate.release()
            return result
        } catch {
            await entry.renderGate.release()
            throw error
        }
    }

    private func entry(for url: URL) async throws -> PDFDocumentEntry {
        let fingerprint = FileContentFingerprint.make(for: url)
        let cacheKey = fingerprint as NSString
        let lookup = lock.withLock { () -> PDFEntryLookup in
            if let cached = cache.object(forKey: cacheKey) {
                return .cached(cached)
            }
            if let pendingLoad = pendingLoads[fingerprint] {
                return .pending(pendingLoad)
            }
            let pendingLoad = PDFPendingLoad()
            pendingLoads[fingerprint] = pendingLoad
            return .load(pendingLoad)
        }
        let pendingLoad: PDFPendingLoad
        switch lookup {
        case let .cached(entry):
            return entry
        case let .pending(load):
            return try await load.value()
        case let .load(load):
            pendingLoad = load
        }

        let result = documentLoader(url)
            .map { Result<PDFDocumentEntry, PresentationPreparationError>.success(PDFDocumentEntry(document: $0)) }
            ?? .failure(.unreadable)

        lock.withLock {
            if case let .success(entry) = result {
                completedLoads += 1
                cache.setObject(entry, forKey: cacheKey)
            }
        }

        await pendingLoad.resolve(result)
        lock.withLock {
            if pendingLoads[fingerprint] === pendingLoad {
                pendingLoads.removeValue(forKey: fingerprint)
            }
        }
        return try result.get()
    }
}

private enum PDFEntryLookup {
    case cached(PDFDocumentEntry)
    case pending(PDFPendingLoad)
    case load(PDFPendingLoad)
}

private final class PDFDocumentEntry: @unchecked Sendable {
    let document: PDFDocument
    let renderGate = PDFRenderGate()

    init(document: PDFDocument) {
        self.document = document
    }
}

private actor PDFPendingLoad {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<PDFDocumentEntry, Error>
    }

    private var result: Result<PDFDocumentEntry, PresentationPreparationError>?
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

    func resolve(_ result: Result<PDFDocumentEntry, PresentationPreparationError>) {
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

private actor PDFRenderGate {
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
