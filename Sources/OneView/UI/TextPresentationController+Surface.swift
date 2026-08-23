import AppKit

extension TextPresentationController {
    var canvasView: NSView {
        surface.canvasView
    }

    var finder: TextDocumentFinder {
        surface.finder
    }
}
