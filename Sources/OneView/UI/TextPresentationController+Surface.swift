import AppKit

extension TextPresentationController {
    package func openFind() {
        finder.open()
    }

    package func findNext(forward: Bool = true) {
        if forward { finder.findNext() } else { finder.findPrevious() }
    }

    package var inputState: TextDocumentWebView {
        surface.webView
    }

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
