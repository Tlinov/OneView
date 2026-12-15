import Foundation
@preconcurrency import PDFKit

/// Creates and validates the visible PDF document entirely on MainActor,
/// across the controller's asynchronous memory-admission boundary.
@MainActor
final class PDFVisibleDocumentLoadSlot {
    private var document: PDFDocument?

    func load(_ source: PDFPreparedSource, password: String? = nil) throws {
        precondition(document == nil)
        try Task.checkCancellation()
        guard source.sourceFingerprint == FileContentFingerprint.make(for: source.url) else {
            throw PresentationPreparationError.sourceChangedDuringPreparation
        }
        guard let document = PDFDocument(url: source.url) else {
            throw PresentationPreparationError.unreadable
        }
        if let password, document.isLocked { _ = document.unlock(withPassword: password) }
        guard !document.isLocked else {
            throw PresentationPreparationError.passwordProtected
        }
        guard document.pageCount > 0 else {
            throw PresentationPreparationError.unreadable
        }
        try Task.checkCancellation()
        guard source.sourceFingerprint == FileContentFingerprint.make(for: source.url),
              source.pageCount == document.pageCount
        else {
            throw PresentationPreparationError.sourceChangedDuringPreparation
        }
        self.document = document
    }

    func take() throws -> PDFDocument {
        guard let document else { throw PresentationPreparationError.unreadable }
        self.document = nil
        return document
    }

    func discard() {
        document = nil
    }
}
