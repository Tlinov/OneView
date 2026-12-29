@preconcurrency import Dispatch
import Foundation
@preconcurrency import PDFKit

/// Coalesces one passive parse and its render gate. A cancelled consumer may
/// leave the parse running, so the session retains its transient reservation
/// until PDFKit actually returns; a completed document is released as soon as
/// its final active consumer leaves instead of entering a cache.
final class PDFDocumentStore: PassivePreviewRendering, @unchecked Sendable {
    typealias DocumentLoader = @Sendable (URL) -> PDFDocument?
    typealias RenderHook = @Sendable () -> Void

    static let shared = PDFDocumentStore()

    private struct SessionRecord {
        let session: PDFDocumentSession
        var consumers: Int
        var entry: PDFDocumentEntry?
        var load: Task<Void, Never>?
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

    func render(_ request: PassivePreviewRequest) async throws -> PassivePreviewArtifact {
        try await render(request, expectedFingerprint: nil, rotation: nil)
    }

    func render(
        _ request: PassivePreviewRequest,
        expectedFingerprint: String?,
        rotation: Int?
    ) async throws -> PassivePreviewArtifact {
        try Task.checkCancellation()
        let fingerprint = FileContentFingerprint.make(for: request.url)
        if let expectedFingerprint, fingerprint != expectedFingerprint {
            throw PresentationPreparationError.sourceChangedDuringPreparation
        }
        let outputWorkingBytes = PassivePreviewOutputMemoryPolicy().workingBytes(
            maximumPixelDimension: request.maxPixelSize
        )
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
                priority: .init(previewPriority: request.priority)
            ) {
                try Task.checkCancellation()
                let renderHook = self.renderHook
                let result = try await entry.document.render { document in
                    renderHook()
                    return try PDFPassivePageRenderer.render(document, request: request, rotation: rotation)
                }
                try Task.checkCancellation()
                guard fingerprint == FileContentFingerprint.make(for: request.url) else {
                    throw PresentationPreparationError.sourceChangedDuringPreparation
                }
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
        let load = Task.detached(priority: priority) { [self] in
            let result: Result<PDFDocumentEntry, Error>
            do {
                let plan = try memoryPolicy.plan(url)
                let entry = try await memoryBudget.withReservation(
                    cost: plan.estimatedWorkingBytes,
                    priority: .init(previewPriority: priority)
                ) {
                    try Task.checkCancellation()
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
        lock.withLock {
            guard sessions[fingerprint]?.session.id == session.id else { return }
            sessions[fingerprint]?.load = load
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
            if case let .success(entry) = result {
                record.entry = entry
            }
            sessions[fingerprint] = record
            return nil
        }
        retired?.document.retire()
    }

    private func releaseSession(for fingerprint: String, sessionID: UUID) {
        let retired: SessionRecord? = lock.withLock {
            guard var record = sessions[fingerprint], record.session.id == sessionID else {
                return nil
            }
            record.consumers -= 1
            if record.consumers == 0 {
                return sessions.removeValue(forKey: fingerprint)
            }
            sessions[fingerprint] = record
            return nil
        }
        // Do not wait for a reservation on behalf of an abandoned rail. A
        // parse already inside PDFKit still holds its reservation until return.
        retired?.load?.cancel()
        retired?.entry?.document.retire()
    }
}
