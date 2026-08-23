@preconcurrency import Dispatch
import Foundation
@preconcurrency import PDFKit

/// Coalesces one passive parse and its render gate. A cancelled consumer may
/// leave the parse running, so the session retains its transient reservation
/// until PDFKit actually returns; a completed document is released as soon as
/// its final active consumer leaves instead of entering a cache.
final class PDFDocumentStore: @unchecked Sendable {
    typealias DocumentLoader = @Sendable (URL) -> PDFDocument?
    typealias RenderHook = @Sendable () -> Void

    static let shared = PDFDocumentStore()

    private struct SessionRecord {
        let session: PDFDocumentSession
        var consumers: Int
        var isLoadComplete: Bool
        var entry: PDFDocumentEntry?
    }

    private let lock = NSLock()
    private let documentLoader: DocumentLoader
    private let renderHook: RenderHook
    private let pdfKitExecutor: PDFKitRenderingExecutor
    private let memoryBudget: PresentationMemoryBudget
    private let memoryPolicy: PDFPreparationMemoryPolicy
    private var sessions: [String: SessionRecord] = [:]
    private var completedLoads = 0

    init(
        documentLoader: @escaping DocumentLoader = { PDFDocument(url: $0) },
        memoryBudget: PresentationMemoryBudget = .shared,
        memoryPolicy: PDFPreparationMemoryPolicy = .standard,
        pdfKitExecutor: PDFKitRenderingExecutor = PDFKitRenderingExecutor(),
        renderHook: @escaping RenderHook = {}
    ) {
        self.documentLoader = documentLoader
        self.renderHook = renderHook
        self.memoryBudget = memoryBudget
        self.memoryPolicy = memoryPolicy
        self.pdfKitExecutor = pdfKitExecutor
    }

    var documentLoads: Int {
        lock.lock()
        defer { lock.unlock() }
        return completedLoads
    }

    func render(
        _ request: PassivePreviewRequest,
        outputWorkingBytes: Int
    ) async throws -> PassivePreviewArtifact {
        let fingerprint = FileContentFingerprint.make(for: request.url)
        let acquisition = acquireSession(for: fingerprint)
        if acquisition.startsLoad {
            startLoad(
                request.url,
                fingerprint: fingerprint,
                session: acquisition.session,
                priority: request.priority
            )
        }
        defer {
            releaseSession(
                for: fingerprint,
                sessionID: acquisition.session.id
            )
        }
        let entry = try await acquisition.session.pendingLoad.value()
        try await entry.renderGate.acquire(priority: request.priority)
        do {
            let result = try await memoryBudget.withReservation(
                cost: outputWorkingBytes,
                priority: .init(taskPriority: request.priority)
            ) {
                try Task.checkCancellation()
                let renderHook = self.renderHook
                let result = try await entry.document.render { document in
                    renderHook()
                    return try PDFPassivePageRenderer.render(document, request: request)
                }
                try Task.checkCancellation()
                return result
            }
            await entry.renderGate.release()
            return result
        } catch {
            await entry.renderGate.release()
            throw error
        }
    }

    private func acquireSession(
        for fingerprint: String
    ) -> (session: PDFDocumentSession, startsLoad: Bool) {
        lock.withLock {
            if var record = sessions[fingerprint] {
                record.consumers += 1
                sessions[fingerprint] = record
                return (record.session, false)
            }
            let session = PDFDocumentSession()
            sessions[fingerprint] = SessionRecord(
                session: session,
                consumers: 1,
                isLoadComplete: false,
                entry: nil
            )
            return (session, true)
        }
    }

    private func startLoad(
        _ url: URL,
        fingerprint: String,
        session: PDFDocumentSession,
        priority: TaskPriority
    ) {
        let documentLoader = documentLoader
        let memoryBudget = memoryBudget
        let memoryPolicy = memoryPolicy
        let pdfKitExecutor = pdfKitExecutor
        Task.detached(priority: priority) { [self] in
            let result: Result<PDFDocumentEntry, Error>
            do {
                let plan = try memoryPolicy.plan(url)
                let entry = try await memoryBudget.withReservation(
                    cost: plan.estimatedWorkingBytes,
                    priority: .init(taskPriority: priority)
                ) {
                    let document = try await pdfKitExecutor.load(
                        url,
                        fingerprint: fingerprint,
                        loader: documentLoader
                    )
                    return PDFDocumentEntry(document: document)
                }
                result = .success(entry)
            } catch {
                result = .failure(error)
            }
            completeLoad(result, fingerprint: fingerprint, sessionID: session.id)
            await session.pendingLoad.resolve(result)
        }
    }

    private func completeLoad(
        _ result: Result<PDFDocumentEntry, Error>,
        fingerprint: String,
        sessionID: UUID
    ) {
        let retired: PDFDocumentEntry? = lock.withLock {
            if case .success = result {
                completedLoads += 1
            }
            guard var record = sessions[fingerprint], record.session.id == sessionID else {
                if case let .success(entry) = result { return entry }
                return nil
            }
            record.isLoadComplete = true
            if case let .success(entry) = result {
                record.entry = entry
            }
            if record.consumers == 0 {
                sessions[fingerprint] = nil
                return record.entry
            } else {
                sessions[fingerprint] = record
                return nil
            }
        }
        retired?.document.retire()
    }

    private func releaseSession(for fingerprint: String, sessionID: UUID) {
        let retired: PDFDocumentEntry? = lock.withLock {
            guard var record = sessions[fingerprint], record.session.id == sessionID else {
                return nil
            }
            record.consumers -= 1
            if record.consumers == 0, record.isLoadComplete {
                sessions[fingerprint] = nil
                return record.entry
            } else {
                sessions[fingerprint] = record
                return nil
            }
        }
        retired?.document.retire()
    }
}

private enum PDFPassivePageRenderer {
    static func render(
        _ document: PDFDocument,
        request: PassivePreviewRequest
    ) throws -> PassivePreviewArtifact {
        guard !document.isLocked else {
            throw PresentationPreparationError.passwordProtected
        }
        guard request.itemIndex >= 0, let page = document.page(at: request.itemIndex) else {
            throw PresentationPreparationError.unreadable
        }

        let bounds = page.bounds(for: .mediaBox)
        let sourceSize = displayedSize(of: bounds.size, rotation: page.rotation)
        let target = ImageRenderPolicy.constrainedSize(
            source: sourceSize,
            maxPixelSize: request.maxPixelSize
        )
        let scale = min(
            CGFloat(request.maxPixelSize) / max(sourceSize.width, 1),
            CGFloat(request.maxPixelSize) / max(sourceSize.height, 1)
        )
        let renderedSize = scale > 1
            ? CGSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
            : target
        let thumbnail = page.thumbnail(of: renderedSize, for: .mediaBox)
        guard let image = thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw PresentationPreparationError.renderingFailed
        }

        return PassivePreviewArtifact(
            image: image,
            sourceGeometry: .points(sourceSize),
            formatName: "PDF",
            itemIndex: request.itemIndex,
            itemCount: document.pageCount
        )
    }

    private static func displayedSize(of mediaBoxSize: CGSize, rotation: Int) -> CGSize {
        let normalizedRotation = ((rotation % 360) + 360) % 360
        guard normalizedRotation == 90 || normalizedRotation == 270 else {
            return mediaBoxSize
        }
        return CGSize(width: mediaBoxSize.height, height: mediaBoxSize.width)
    }
}

/// One dedicated executor domain for passive PDFKit work. A document is
/// created, queried, rendered, and cleared only on this serial queue. The
/// wrapper may travel between async coordinators, but the PDFKit object itself
/// never leaves the executor closure.
final class PDFKitRenderingExecutor: @unchecked Sendable {
    private let queue: DispatchQueue
    private let identityKey = DispatchSpecificKey<UUID>()
    private let identity = UUID()

    init(label: String = "com.oneview.pdfkit.passive") {
        queue = DispatchQueue(label: label, qos: .userInitiated)
        queue.setSpecific(key: identityKey, value: identity)
    }

    var isCurrentExecutor: Bool {
        DispatchQueue.getSpecific(key: identityKey) == identity
    }

    func load(
        _ url: URL,
        fingerprint: String,
        loader: @escaping PDFDocumentStore.DocumentLoader
    ) async throws -> PDFKitSerialDocument {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                let result = Result<PDFKitSerialDocument, Error> {
                    precondition(isCurrentExecutor)
                    guard let document = loader(url) else {
                        throw PresentationPreparationError.unreadable
                    }
                    guard fingerprint == FileContentFingerprint.make(for: url) else {
                        throw PresentationPreparationError.sourceChangedDuringPreparation
                    }
                    return PDFKitSerialDocument(document: document, executor: self)
                }
                continuation.resume(with: result)
            }
        }
    }

    fileprivate func render<Value: Sendable>(
        _ owner: PDFKitSerialDocument,
        operation: @escaping @Sendable (PDFDocument) throws -> Value
    ) async throws -> Value {
        let cancellation = PDFKitQueuedOperationCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    let result = Result<Value, Error> {
                        precondition(self.isCurrentExecutor)
                        try cancellation.checkCancellation()
                        guard let document = owner.documentOnExecutor else {
                            throw CancellationError()
                        }
                        return try operation(document)
                    }
                    continuation.resume(with: result)
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    fileprivate func retire(_ owner: PDFKitSerialDocument) {
        queue.async { [self] in
            precondition(isCurrentExecutor)
            owner.retireOnExecutor()
        }
    }
}

final class PDFKitSerialDocument: @unchecked Sendable {
    fileprivate var documentOnExecutor: PDFDocument?
    private let executor: PDFKitRenderingExecutor
    private let retirementLock = NSLock()
    private var retirementRequested = false

    fileprivate init(document: PDFDocument, executor: PDFKitRenderingExecutor) {
        documentOnExecutor = document
        self.executor = executor
    }

    deinit {
        precondition(
            documentOnExecutor == nil,
            "A passive PDFKit document must retire on its serial executor"
        )
    }

    fileprivate func render<Value: Sendable>(
        _ operation: @escaping @Sendable (PDFDocument) throws -> Value
    ) async throws -> Value {
        try await executor.render(self, operation: operation)
    }

    fileprivate func retire() {
        let shouldRetire = retirementLock.withLock {
            guard !retirementRequested else { return false }
            retirementRequested = true
            return true
        }
        guard shouldRetire else { return }
        executor.retire(self)
    }

    fileprivate func retireOnExecutor() {
        documentOnExecutor = nil
    }
}

private final class PDFKitQueuedOperationCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var isCancelled = false

    func cancel() {
        lock.withLock { isCancelled = true }
    }

    func checkCancellation() throws {
        if lock.withLock({ isCancelled }) {
            throw CancellationError()
        }
    }
}

private final class PDFDocumentSession: @unchecked Sendable {
    let id = UUID()
    let pendingLoad = PDFPendingLoad()
}

private final class PDFDocumentEntry: Sendable {
    let document: PDFKitSerialDocument
    let renderGate = PDFRenderGate()

    init(document: PDFKitSerialDocument) {
        self.document = document
    }

    deinit {
        document.retire()
    }
}

private actor PDFPendingLoad {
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
