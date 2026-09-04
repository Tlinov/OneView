import AppKit

/// A document renderer that needs one begin/end boundary around a sequence of
/// synchronous canvas magnification changes.
@MainActor
protocol ImageCanvasZoomTransactionParticipant: AnyObject {
    func imageCanvasMagnificationDidBegin()
    func imageCanvasMagnificationDidEnd()
}

struct ImageCanvasMagnificationTransactionState {
    var isActive = false
    var owner: ObjectIdentifier?
}

extension ImageCanvasScrollView {
    var magnificationTransactionParticipant: ImageCanvasZoomTransactionParticipant? {
        documentView as? ImageCanvasZoomTransactionParticipant
    }

    func synchronizeMagnificationTransactionOwner() {
        let owner = documentView.map(ObjectIdentifier.init)
        guard owner != magnificationTransactionState.owner else { return }
        magnificationTransactionState.owner = owner
        magnificationTransactionState.isActive = false
    }

    @discardableResult
    func beginDocumentMagnificationTransaction() -> Bool {
        synchronizeMagnificationTransactionOwner()
        guard let participant = magnificationTransactionParticipant,
              !magnificationTransactionState.isActive
        else { return false }
        magnificationTransactionState.isActive = true
        participant.imageCanvasMagnificationDidBegin()
        return true
    }

    func endDocumentMagnificationTransaction() {
        guard magnificationTransactionState.isActive else { return }
        magnificationTransactionState.isActive = false
        magnificationTransactionParticipant?.imageCanvasMagnificationDidEnd()
    }
}
