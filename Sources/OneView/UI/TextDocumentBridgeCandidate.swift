import Foundation

@MainActor
struct TextDocumentBridgeCandidate {
    let document: TextDocumentBridgeDocument
    let update: TextDocumentSurfaceUpdate
    let initialScrollTop: CGFloat
    let viewportCheckpoint: TextDocumentViewportCheckpoint?

    func retainingViewport(
        _ checkpoint: TextDocumentViewportCheckpoint,
        initialScrollTop: CGFloat
    ) -> Self {
        Self(
            document: document,
            update: update,
            initialScrollTop: initialScrollTop,
            viewportCheckpoint: checkpoint
        )
    }
}
