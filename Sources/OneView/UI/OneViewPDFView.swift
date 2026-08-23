import AppKit
@preconcurrency import PDFKit

final class OneViewPDFView: PDFView {
    var loadingRevision: UInt64 = 0
    var onDisplayCycle: ((UInt64) -> Void)?

    override func viewWillDraw() {
        super.viewWillDraw()
        let revision = loadingRevision
        guard revision > 0 else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, loadingRevision == revision else { return }
            onDisplayCycle?(revision)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let outerScrollView = enclosingImageCanvasScrollView else {
            super.scrollWheel(with: event)
            return
        }
        outerScrollView.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        guard let outerScrollView = enclosingImageCanvasScrollView else {
            super.magnify(with: event)
            return
        }
        outerScrollView.magnify(with: event)
    }
}
