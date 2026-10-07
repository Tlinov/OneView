import AppKit
@preconcurrency import PDFKit

extension PDFPresentationController {
    struct FullScreenReadingAnchor {
        let page: PDFPage
        let point: CGPoint
        let viewportFraction: CGPoint
    }

    func beginFullScreenResize() {
        guard isActive else { return }
        fullScreenResizeRevision &+= 1
        fullScreenReadingAnchor = captureFullScreenReadingAnchor()
    }

    @discardableResult
    func restoreFullScreenReadingAnchor() -> Bool {
        guard let anchor = fullScreenReadingAnchor,
              let clip = canvasView.pdfView.nativeScrollView?.contentView
        else { return false }
        let view = canvasView.pdfView
        let viewport = view.convert(clip.bounds, from: clip)
        let point = CGPoint(
            x: viewport.minX + viewport.width * anchor.viewportFraction.x,
            y: viewport.minY + viewport.height * anchor.viewportFraction.y
        )
        positionDocument(point: anchor.point, on: anchor.page, at: point)
        return true
    }

    package func finishFullScreenResize(in window: NSWindow) {
        guard canvasView.window === window, fullScreenReadingAnchor != nil else { return }
        let revision = fullScreenResizeRevision
        // All window observers finish first, including chrome restoration.
        // A later fullscreen request or retirement invalidates this completion.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, canvasView.window === window,
                  fullScreenResizeRevision == revision, fullScreenReadingAnchor != nil
            else { return }
            window.contentView?.layoutSubtreeIfNeeded()
            canvasView.pdfView.layoutSubtreeIfNeeded()
            guard canvasView.window === window, fullScreenResizeRevision == revision,
                  fullScreenReadingAnchor != nil
            else { return }
            restoreFullScreenReadingAnchor()
            fullScreenReadingAnchor = nil
            nativeStateChanged()
        }
    }

    func cancelFullScreenResize() {
        fullScreenResizeRevision &+= 1
        fullScreenReadingAnchor = nil
    }

    private func captureFullScreenReadingAnchor() -> FullScreenReadingAnchor? {
        let view = canvasView.pdfView
        guard let page = view.currentDestination?.page ?? view.currentPage,
              let clip = view.nativeScrollView?.contentView
        else { return nil }
        let viewport = view.convert(clip.bounds, from: clip)
        guard viewport.width > 0, viewport.height > 0 else { return nil }
        let visible = viewport.intersection(view.convert(page.bounds(for: .cropBox), from: page))
        guard !visible.isEmpty, !visible.isNull else { return nil }
        // Keep PDFKit's reading page, including an outline/history destination
        // when fullscreen happens to expose several complete pages at once.
        let point = CGPoint(
            x: min(max(viewport.midX, visible.minX), visible.maxX),
            y: view.isFlipped ? visible.minY : visible.maxY
        )
        return FullScreenReadingAnchor(
            page: page,
            point: view.convert(point, to: page),
            viewportFraction: CGPoint(
                x: (point.x - viewport.minX) / viewport.width,
                y: (point.y - viewport.minY) / viewport.height
            )
        )
    }
}
