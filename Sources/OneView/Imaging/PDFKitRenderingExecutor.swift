@preconcurrency import Dispatch
import Foundation
@preconcurrency import PDFKit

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

    func render<Value: Sendable>(
        _ operation: @escaping @Sendable (PDFDocument) throws -> Value
    ) async throws -> Value {
        try await executor.render(self, operation: operation)
    }

    func retire() {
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
