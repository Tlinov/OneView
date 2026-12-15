import AppKit
@preconcurrency import PDFKit

package extension PDFPresentationController {
    func scrollViewport(forward: Bool) {
        guard let scroll = canvasView.pdfView.nativeScrollView else { return }
        var bounds = scroll.contentView.bounds
        let direction: CGFloat = forward == (scroll.documentView?.isFlipped == true) ? 1 : -1
        bounds.origin.y += direction * max(bounds.height - 40, 1)
        scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Moves the native viewport by screen points; positive values read right
    /// and down. Returns false when the document has no room in that direction.
    @discardableResult
    internal func scrollViewport(by screenDelta: CGPoint) -> Bool {
        guard let scroll = canvasView.pdfView.nativeScrollView else { return false }
        let clip = scroll.contentView
        let current = clip.bounds
        // PDFKit magnifies the clip coordinate system, so one screen point
        // spans a zoom-dependent number of document units.
        let unitsPerPoint = CGSize(
            width: current.width / max(clip.frame.width, 1),
            height: current.height / max(clip.frame.height, 1)
        )
        let vertical: CGFloat = scroll.documentView?.isFlipped == true ? 1 : -1
        var proposed = current
        proposed.origin.x += screenDelta.x * unitsPerPoint.width
        proposed.origin.y += vertical * screenDelta.y * unitsPerPoint.height
        let origin = clip.constrainBoundsRect(proposed).origin
        let halfPixel = 0.5 / max(canvasView.window?.backingScaleFactor ?? 1, 1)
        guard abs(origin.x - current.origin.x) > halfPixel * unitsPerPoint.width
            || abs(origin.y - current.origin.y) > halfPixel * unitsPerPoint.height
        else { return false }
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
        return true
    }

    /// Sub-pixel smooth vertical scroll step used by discrete mouse-wheel gliding.
    /// Uses `setBoundsOrigin` rather than `scroll(to:)` so zoomed PDF pages never
    /// quantize to whole document points at 120 Hz.
    @discardableResult
    internal func applySmoothScrollStep(screenDeltaY: CGFloat) -> Bool {
        guard let scroll = canvasView.pdfView.nativeScrollView else { return false }
        let clip = scroll.contentView
        let current = clip.bounds
        let unitsPerPoint = current.height / max(clip.frame.height, 1)
        let vertical: CGFloat = scroll.documentView?.isFlipped == true ? 1 : -1
        var proposed = current
        proposed.origin.y += vertical * screenDeltaY * unitsPerPoint
        let origin = clip.constrainBoundsRect(proposed).origin
        guard abs(origin.y - current.origin.y) > 0.001 * unitsPerPoint else { return false }
        clip.setBoundsOrigin(origin)
        clip.needsDisplay = true
        scroll.reflectScrolledClipView(clip)
        return true
    }

    /// The one keyboard reading path for app and embedded hosts.
    func handleArrowKey(
        _ keyCode: UInt16,
        isRepeat: Bool,
        navigateSibling: ((NavigationDirection) -> Void)? = nil
    ) -> Bool {
        canvasView.pdfView.handleArrowKey(
            keyCode,
            isRepeat: isRepeat,
            navigateSibling: navigateSibling
        )
    }
}
