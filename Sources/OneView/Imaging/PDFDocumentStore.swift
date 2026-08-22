import Foundation
import PDFKit

/// One parsed PDF lives under its content fingerprint and is reused across
/// pages and preview sizes. Parsing runs away from the caller's executor;
/// cancelled waiters leave immediately without cancelling a shared parse.
final class PDFDocumentStore: @unchecked Sendable {
    typealias DocumentLoader = @Sendable (URL) -> PDFDocument?

    static let shared = PDFDocumentStore()

    private struct CachedDocument {
        let admissionID: UUID
        let artifactID: PresentationResourceBudget.ArtifactID
        let entry: PDFDocumentEntry
        var accessSequence: UInt64
    }

    private let lock = NSLock()
    private let countLimit: Int
    private let documentLoader: DocumentLoader
    private let resourceBudget: PresentationResourceBudget
    private let resourceOwnerID = UUID()
    private var cache: [String: CachedDocument] = [:]
    private var pendingLoads: [String: PDFPendingLoad] = [:]
    private var cacheAccessSequence: UInt64 = 0
    private var completedLoads = 0

    init(
        countLimit: Int = 4,
        documentLoader: @escaping DocumentLoader = { PDFDocument(url: $0) },
        resourceBudget: PresentationResourceBudget = .shared
    ) {
        self.countLimit = max(countLimit, 1)
        self.documentLoader = documentLoader
        self.resourceBudget = resourceBudget
    }

    deinit {
        let resourceBudget = resourceBudget
        let resourceOwnerID = resourceOwnerID
        Task { await resourceBudget.retireOwner(resourceOwnerID) }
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
        let entry = try await entry(for: url, priority: priority)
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

    private func entry(for url: URL, priority: TaskPriority) async throws -> PDFDocumentEntry {
        let fingerprint = FileContentFingerprint.make(for: url)
        let lookup = lock.withLock { () -> PDFEntryLookup in
            if var cached = cache[fingerprint] {
                cacheAccessSequence &+= 1
                cached.accessSequence = cacheAccessSequence
                cache[fingerprint] = cached
                return .cached(cached.entry, cached.artifactID)
            }
            if let pendingLoad = pendingLoads[fingerprint] {
                return .pending(pendingLoad)
            }
            let pendingLoad = PDFPendingLoad()
            pendingLoads[fingerprint] = pendingLoad
            return .load(pendingLoad)
        }
        switch lookup {
        case let .cached(entry, artifactID):
            await resourceBudget.touch(artifactID)
            return entry
        case let .pending(load):
            return try await load.value()
        case let .load(load):
            startLoad(
                url,
                fingerprint: fingerprint,
                pendingLoad: load,
                priority: priority
            )
            return try await load.value()
        }
    }

    private func startLoad(
        _ url: URL,
        fingerprint: String,
        pendingLoad: PDFPendingLoad,
        priority: TaskPriority
    ) {
        let documentLoader = documentLoader
        Task.detached(priority: priority) { [self] in
            let result = documentLoader(url)
                .map {
                    Result<PDFDocumentEntry, PresentationPreparationError>.success(
                        PDFDocumentEntry(document: $0)
                    )
                }
                ?? .failure(.unreadable)
            await completeLoad(
                result,
                url: url,
                fingerprint: fingerprint,
                pendingLoad: pendingLoad
            )
        }
    }

    private func completeLoad(
        _ result: Result<PDFDocumentEntry, PresentationPreparationError>,
        url: URL,
        fingerprint: String,
        pendingLoad: PDFPendingLoad
    ) async {
        if case let .success(entry) = result {
            let admissionID = UUID()
            let artifactID = artifactID(
                fingerprint: fingerprint,
                admissionID: admissionID
            )
            lock.withLock {
                cacheAccessSequence &+= 1
                completedLoads += 1
                cache[fingerprint] = CachedDocument(
                    admissionID: admissionID,
                    artifactID: artifactID,
                    entry: entry,
                    accessSequence: cacheAccessSequence
                )
            }
            let admitted = await resourceBudget.admit(
                artifactID,
                cost: Self.sourceByteCost(for: url),
                retention: .passive
            ) { [weak self, admissionID] in
                self?.evictFromBudget(fingerprint, admissionID: admissionID)
            }
            if admitted {
                await pruneCacheIfNeeded()
            } else {
                evictFromBudget(fingerprint, admissionID: admissionID)
            }
        }

        await pendingLoad.resolve(result)
        lock.withLock {
            if pendingLoads[fingerprint] === pendingLoad {
                pendingLoads.removeValue(forKey: fingerprint)
            }
        }
    }

    private func pruneCacheIfNeeded() async {
        let removed = lock.withLock { () -> [CachedDocument] in
            guard cache.count > countLimit else { return [] }
            let removalCount = cache.count - countLimit
            let fingerprints = cache
                .sorted { $0.value.accessSequence < $1.value.accessSequence }
                .prefix(removalCount)
                .map(\.key)
            return fingerprints.compactMap { cache.removeValue(forKey: $0) }
        }
        for cached in removed {
            await resourceBudget.remove(cached.artifactID)
        }
    }

    private func artifactID(
        fingerprint: String,
        admissionID: UUID
    ) -> PresentationResourceBudget.ArtifactID {
        PresentationResourceBudget.ArtifactID(
            owner: resourceOwnerID,
            key: "\(fingerprint)|\(admissionID.uuidString)"
        )
    }

    private func evictFromBudget(_ fingerprint: String, admissionID: UUID) {
        lock.withLock {
            guard cache[fingerprint]?.admissionID == admissionID else { return }
            cache[fingerprint] = nil
        }
    }

    /// PDFKit does not expose its private heap usage. The ledger therefore
    /// charges the measurable allocated source bytes, while `countLimit`
    /// independently bounds opaque PDFKit object overhead.
    private static func sourceByteCost(for url: URL) -> Int {
        let values = try? url.resourceValues(forKeys: [
            .fileAllocatedSizeKey,
            .fileSizeKey,
        ])
        return max(values?.fileAllocatedSize ?? values?.fileSize ?? 0, 1)
    }
}

private enum PDFEntryLookup {
    case cached(PDFDocumentEntry, PresentationResourceBudget.ArtifactID)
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
