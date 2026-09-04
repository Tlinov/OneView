import AppKit

/// A document renderer that needs one begin/end boundary around a sequence of
/// synchronous canvas magnification changes.
@MainActor
protocol ImageCanvasZoomTransactionParticipant: AnyObject {
    func imageCanvasMagnificationDidBegin()
    func imageCanvasMagnificationDidEnd()
}

struct ImageCanvasMagnificationAnchor {
    let screenPoint: CGPoint?
    let documentPoint: CGPoint
}

typealias ImageCanvasMagnificationStep = @MainActor (
    _ factor: CGFloat,
    _ anchor: ImageCanvasMagnificationAnchor
) -> Void

/// A renderer whose viewport crosses a process boundary can admit only one
/// complete window + canvas + renderer step at a time. Raw trackpad packets are
/// coalesced behind that visible-frame receipt instead of queuing conflicting
/// geometry in two processes.
@MainActor
protocol ImageCanvasMagnificationStepScheduling: AnyObject {
    func imageCanvasScheduleMagnificationStep(
        factor: CGFloat,
        anchor: ImageCanvasMagnificationAnchor,
        perform: @escaping ImageCanvasMagnificationStep
    )
}

struct ImageCanvasMagnificationTransactionState {
    var isActive = false
    var owner: ObjectIdentifier?
}

extension ImageCanvasScrollView {
    var magnificationTransactionParticipant: ImageCanvasZoomTransactionParticipant? {
        documentView as? ImageCanvasZoomTransactionParticipant
    }

    var magnificationStepScheduler: ImageCanvasMagnificationStepScheduling? {
        documentView as? ImageCanvasMagnificationStepScheduling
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
