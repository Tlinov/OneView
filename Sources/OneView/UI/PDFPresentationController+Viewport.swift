import AppKit
@preconcurrency import PDFKit

package extension PDFPresentationController {
    internal struct Anchor {
        let page: PDFPage
        let point: CGPoint
        let viewportPoint: CGPoint
        let screenPoint: CGPoint?
    }

    internal var viewportSize: CGSize {
        canvasView.pdfView.nativeScrollView?.contentSize ?? canvasView.pdfView.bounds.size
    }

    func fitWidth() {
        let width = viewportSize.width
        guard width > 0 else { return }
        setScale(width / max(sourceGeometry.size.width, 1))
        windowCoupledScale = canvasView.pdfView.scaleFactor
    }

    func fitPage() {
        let page = canvasView.pdfView.currentDestination?.page ?? canvasView.pdfView.currentPage
        let size = viewportSize
        setScale(min(
            size.width / max(sourceGeometry.size.width, 1),
            size.height / max(sourceGeometry.size.height + 16, 1)
        ))
        windowCoupledScale = canvasView.pdfView.scaleFactor
        if let page { goToPageTop(page) }
    }

    func setScale(_ value: CGFloat, at point: CGPoint? = nil) {
        guard value.isFinite, value > 0 else { return }
        let view = canvasView.pdfView
        let anchor = captureAnchor(at: point)
        view.scaleFactor = min(max(value, view.minScaleFactor), view.maxScaleFactor)
        view.layoutDocumentView()
        view.layoutSubtreeIfNeeded()
        if let anchor { restoreAnchor(anchor) }
        nativeStateChanged()
    }

    func zoom(by factor: CGFloat, at point: CGPoint? = nil) {
        guard factor.isFinite, factor > 0, factor != 1 else { return }
        let view = canvasView.pdfView
        let anchor = captureAnchor(at: point)
        let oldSize = view.bounds.size
        let oldScale = view.scaleFactor
        let coupledScale = windowCoupledScale
        let tolerance = coupledScale * 0.5 / max(oldSize.width * (view.window?.backingScaleFactor ?? 1), 1)
        if factor < 1, oldScale > coupledScale + tolerance {
            setScale(max(oldScale * factor, coupledScale), at: point)
            return
        }
        if factor > 1, oldScale < coupledScale - tolerance {
            setScale(min(oldScale * factor, coupledScale), at: point)
            return
        }
        if let plan = windowScaler.plan(factor, anchor?.screenPoint) {
            guard let windowSize = view.window?.contentView?.bounds.size else { return }
            let target = CGSize(
                width: oldSize.width + plan.contentSize.width - windowSize.width,
                height: oldSize.height + plan.contentSize.height - windowSize.height
            )
            guard target.width > 0, target.height > 0 else { return }
            canvasView.frame.size = target
            canvasView.layoutSubtreeIfNeeded()
            view.scaleFactor = oldScale * target.width / max(oldSize.width, 1)
            guard windowScaler.commit(plan) != nil else {
                canvasView.frame.size = oldSize
                view.scaleFactor = oldScale
                canvasView.layoutSubtreeIfNeeded()
                return
            }
            windowCoupledScale *= target.width / max(oldSize.width, 1)
        } else {
            view.scaleFactor = min(max(oldScale * factor, view.minScaleFactor), view.maxScaleFactor)
        }
        view.layoutDocumentView()
        view.layoutSubtreeIfNeeded()
        if let anchor { restoreAnchor(anchor) }
        nativeStateChanged()
    }

    internal func goToPageTop(_ page: PDFPage) {
        let view = canvasView.pdfView
        let pageRect = view.convert(page.bounds(for: .cropBox), from: page)
        let top = CGPoint(x: pageRect.minX, y: view.isFlipped ? pageRect.minY : pageRect.maxY)
        view.go(to: PDFDestination(page: page, at: view.convert(top, to: page)))
        nativeStateChanged()
    }

    func goBack() {
        canvasView.pdfView.goBack(nil)
        nativeStateChanged()
    }

    func goForward() {
        canvasView.pdfView.goForward(nil)
        nativeStateChanged()
    }

    func scrollViewport(forward: Bool) {
        guard let scroll = canvasView.pdfView.nativeScrollView else { return }
        var bounds = scroll.contentView.bounds
        let direction: CGFloat = forward == (scroll.documentView?.isFlipped == true) ? 1 : -1
        bounds.origin.y += direction * max(bounds.height - 40, 1)
        scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func printDocument() {
        guard document.allowsPrinting else { return }
        canvasView.pdfView.print(with: NSPrintInfo.shared, autoRotate: true)
    }

    internal func captureAnchor(at point: CGPoint?) -> Anchor? {
        let view = canvasView.pdfView
        let anchorPoint: CGPoint
        let page: PDFPage
        if let point {
            guard let pointedPage = view.page(for: point, nearest: true) else { return nil }
            anchorPoint = point
            page = pointedPage
        } else {
            guard let readingPage = view.currentDestination?.page ?? view.currentPage else { return nil }
            let visible = view.bounds.intersection(view.convert(readingPage.bounds(for: .cropBox), from: readingPage))
            guard !visible.isEmpty, !visible.isNull else { return nil }
            // Keyboard zoom follows the reading page even when a large viewport
            // exposes several pages. Pointer zoom still follows its exact point.
            anchorPoint = CGPoint(x: visible.midX, y: visible.midY)
            page = readingPage
        }
        return Anchor(
            page: page,
            point: view.convert(anchorPoint, to: page),
            viewportPoint: anchorPoint,
            screenPoint: view.window?.convertPoint(toScreen: view.convert(anchorPoint, to: nil))
        )
    }

    internal func restoreAnchor(_ anchor: Anchor) {
        let view = canvasView.pdfView
        let desired: CGPoint = if let screenPoint = anchor.screenPoint, let window = view.window {
            view.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        } else {
            anchor.viewportPoint
        }
        positionDocument(point: anchor.point, on: anchor.page, at: desired)
    }

    internal func positionDocument(point: CGPoint, on page: PDFPage, at desired: CGPoint) {
        let view = canvasView.pdfView
        guard let scroll = view.nativeScrollView else { return }
        let actualInClip = scroll.contentView.convert(view.convert(point, from: page), from: view)
        let desiredInClip = scroll.contentView.convert(desired, from: view)
        var bounds = scroll.contentView.bounds
        bounds.origin.x += actualInClip.x - desiredInClip.x
        bounds.origin.y += actualInClip.y - desiredInClip.y
        let clip = scroll.contentView
        // PDFKit magnifies this clip's coordinate system. macOS 26 rounds
        // scroll(to:) in document points, multiplying its error by the zoom.
        // Keep the native constraints, then apply the exact native viewport.
        clip.setBoundsOrigin(clip.constrainBoundsRect(bounds).origin)
        clip.needsDisplay = true
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}
