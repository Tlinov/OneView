import AppKit

extension TextPresentationController {
    var canvasView: NSView {
        surface.canvasView
    }

    var finder: TextDocumentFinder {
        surface.finder
    }

    func attachToViewHierarchy(lease: UUID) {
        surface.attachToViewHierarchy(lease: lease)
    }

    func detachFromViewHierarchy(lease: UUID) {
        surface.detachFromViewHierarchy(lease: lease)
    }
}
