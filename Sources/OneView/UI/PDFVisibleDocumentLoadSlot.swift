import Foundation
@preconcurrency import PDFKit

/// Creates and validates the visible PDF document entirely on MainActor,
/// across the controller's asynchronous memory-admission boundary.
@MainActor
final class PDFVisibleDocumentLoadSlot {
    private var document: PDFDocument?

    static func open(_ source: PDFPreparedSource, password: String?) async throws -> PDFDocument {
        let slot = PDFVisibleDocumentLoadSlot()
        try await source.memoryBudget.withReservation(cost: source.parseWorkingBytes, priority: .visible) {
            try await slot.load(source, password: password)
        }
        try Task.checkCancellation()
        guard let document = slot.document else { throw PresentationPreparationError.unreadable }
        guard source.sourceFingerprint == FileContentFingerprint.make(for: source.url) else {
            throw PresentationPreparationError.sourceChangedDuringPreparation
        }
        return document
    }

    private func load(_ source: PDFPreparedSource, password: String?) throws {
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
        guard source.pageCount == document.pageCount else {
            throw PresentationPreparationError.sourceChangedDuringPreparation
        }
        self.document = document
    }
}
