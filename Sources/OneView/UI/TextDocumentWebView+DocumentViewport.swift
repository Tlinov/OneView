import Foundation

extension TextDocumentWebView {
    func captureDocumentViewportCheckpoint(
        deadline: PresentationReadinessDeadline
    ) async throws -> TextDocumentViewportCheckpoint {
        try await viewportController.captureCheckpoint(in: self, deadline: deadline)
    }

    func stageDocumentViewport(
        scrollOffset: CGFloat,
        deadline: PresentationReadinessDeadline
    ) async throws {
        try await viewportController.stageDocument(
            in: self,
            restoredScrollTop: scrollOffset,
            deadline: deadline
        )
    }

    func restoreDocumentViewport(
        _ checkpoint: TextDocumentViewportCheckpoint,
        deadline: PresentationReadinessDeadline
    ) async throws {
        try await viewportController.restoreDocument(checkpoint, in: self, deadline: deadline)
    }
}
