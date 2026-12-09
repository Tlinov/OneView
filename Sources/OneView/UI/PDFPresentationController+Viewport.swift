import AppKit
@preconcurrency import PDFKit

enum PDFFitIntent: Equatable {
    case width
    case page
    case textColumn
}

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
        applyFit(.width)
    }

    func fitTextColumn() {
        applyFit(.textColumn)
    }

    func fitPage() {
        let page = canvasView.pdfView.currentDestination?.page ?? canvasView.pdfView.currentPage
        guard applyFit(.page) else { return }
        if let page { goToPageTop(page) }
    }

    func showActualSize() {
        fitIntent = nil
        setScale(1)
    }

    func toggleActualSize(at point: CGPoint? = nil) {
        let currentScale = canvasView.pdfView.scaleFactor
        if abs(windowCoupledScale - 1) < 0.01 {
            if isAtWindowCoupledScale {
                fitIntent = nil
                setScale(2, at: point)
            } else {
                fitPage()
            }
        } else if abs(currentScale - 1) < 0.01 {
            fitPage()
        } else {
            fitIntent = nil
            setScale(1, at: point)
        }
    }

    func rotateLeft() {
        rotateCurrentPage(by: -90)
    }

    func rotateRight() {
        rotateCurrentPage(by: 90)
    }

    private func rotateCurrentPage(by degrees: Int) {
        let view = canvasView.pdfView
        guard let page = view.currentPage else { return }
        let wasCoupled = isAtWindowCoupledScale
        let activeFitIntent = fitIntent
        page.rotation = (((page.rotation + degrees) % 360) + 360) % 360
        view.layoutDocumentView()
        view.layoutSubtreeIfNeeded()
        nativeStateChanged()
        if wasCoupled, let activeFitIntent {
            applyFit(activeFitIntent)
        }
    }

    /// Keeps the reader's fit when the viewport itself changes: a sidebar,
    /// a manual window resize or fullscreen. Detail zoom and window zoom own
    /// their scale and therefore suspend this until the coupled scale returns.
    internal func refitAfterViewportChange() {
        guard let fitIntent, !isApplyingWindowZoom, isAtWindowCoupledScale else { return }
        applyFit(fitIntent)
    }

    internal var isAtWindowCoupledScale: Bool {
        let scale = canvasView.pdfView.scaleFactor
        return abs(scale - windowCoupledScale) <= max(windowCoupledScale, 0.01) * 0.001
    }

    internal func resolvedContentColumn() -> PDFContentColumn {
        if let cached = cachedContentColumn, cached.fingerprint == sourceFingerprint {
            return cached.column
        }
        guard let document = ownedDocument else { return .fullPage }
        let detected = PDFContentColumnDetector.detect(in: document, preferredPageIndex: pageIndex)
        cachedContentColumn = (sourceFingerprint, detected)
        return detected
    }

    @discardableResult
    internal func applyFit(_ intent: PDFFitIntent) -> Bool {
        let size = viewportSize
        guard size.width > 0, size.height > 0 else { return false }
        let pageSize = sourceGeometry.size
        let widthScale = size.width / max(pageSize.width, 1)
        switch intent {
        case .width:
            setScale(widthScale)
        case .page:
            let verticalBreakMargin: CGFloat = pageCount > 1 ? 16 : 0
            setScale(min(widthScale, size.height / max(pageSize.height + verticalBreakMargin, 1)))
        case .textColumn:
            let column = resolvedContentColumn()
            let columnWidth = max(pageSize.width * column.normalizedWidth, 1)
            setScale(size.width / columnWidth)
            centerCurrentPageOnContentColumn(column)
        }
        windowCoupledScale = canvasView.pdfView.scaleFactor
        fitIntent = intent
        return true
    }

    private func centerCurrentPageOnContentColumn(_ column: PDFContentColumn) {
        let view = canvasView.pdfView
        guard view.bounds.width > 0, view.bounds.height > 0,
              let anchor = captureAnchor(at: nil)
        else { return }
        let bounds = anchor.page.bounds(for: .cropBox)
        let columnCenterX = bounds.minX + bounds.width * column.normalizedMidX
        positionDocument(
            point: CGPoint(x: columnCenterX, y: anchor.point.y),
            on: anchor.page,
            at: CGPoint(x: view.bounds.midX, y: anchor.viewportPoint.y)
        )
    }

    func setScale(_ value: CGFloat, at point: CGPoint? = nil) {
        guard value.isFinite, value > 0 else { return }
        let view = canvasView.pdfView
        view.stopSmoothScroll()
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
        view.stopSmoothScroll()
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
            isApplyingWindowZoom = true
            defer { isApplyingWindowZoom = false }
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
        view.stopSmoothScroll()
        let pageRect = view.convert(page.bounds(for: .cropBox), from: page)
        let top = CGPoint(x: pageRect.minX, y: view.isFlipped ? pageRect.minY : pageRect.maxY)
        view.go(to: PDFDestination(page: page, at: view.convert(top, to: page)))
        nativeStateChanged()
    }

    func goBack() {
        if let snapshot = linkPreview.popBack(current: captureJumpSnapshot()) {
            restoreJumpSnapshot(snapshot)
            return
        }
        canvasView.pdfView.goBack(nil)
        nativeStateChanged()
    }

    func goForward() {
        if let snapshot = linkPreview.popForward(current: captureJumpSnapshot()) {
            restoreJumpSnapshot(snapshot)
            return
        }
        canvasView.pdfView.goForward(nil)
        nativeStateChanged()
    }

    internal func captureJumpSnapshot() -> PDFJumpSnapshot? {
        let view = canvasView.pdfView
        guard let document = ownedDocument,
              let anchor = captureAnchor(at: nil)
        else { return nil }
        let pageIdx = document.index(for: anchor.page)
        guard pageIdx >= 0 else { return nil }
        let bounds = anchor.page.bounds(for: .cropBox)
        return PDFJumpSnapshot(
            pageIndex: pageIdx,
            normalizedX: min(max((anchor.point.x - bounds.minX) / max(bounds.width, 1), 0), 1),
            normalizedY: min(max((anchor.point.y - bounds.minY) / max(bounds.height, 1), 0), 1),
            viewportPoint: anchor.viewportPoint,
            scaleFactor: view.scaleFactor,
            windowCoupledScale: windowCoupledScale,
            fitIntent: fitIntent,
            wasAtWindowCoupledScale: isAtWindowCoupledScale
        )
    }

    internal func restoreJumpSnapshot(_ snapshot: PDFJumpSnapshot) {
        guard let document = ownedDocument,
              let page = document.page(at: min(max(snapshot.pageIndex, 0), document.pageCount - 1))
        else { return }
        let view = canvasView.pdfView
        view.stopSmoothScroll()
        if snapshot.wasAtWindowCoupledScale, let intent = snapshot.fitIntent {
            _ = applyFit(intent)
        } else {
            fitIntent = snapshot.fitIntent
            windowCoupledScale = snapshot.windowCoupledScale
            view.scaleFactor = min(max(snapshot.scaleFactor, view.minScaleFactor), view.maxScaleFactor)
            view.layoutDocumentView()
            view.layoutSubtreeIfNeeded()
        }
        let bounds = page.bounds(for: .cropBox)
        let targetPoint = CGPoint(
            x: bounds.minX + bounds.width * snapshot.normalizedX,
            y: bounds.minY + bounds.height * snapshot.normalizedY
        )
        view.go(to: PDFDestination(page: page, at: targetPoint))
        positionDocument(point: targetPoint, on: page, at: snapshot.viewportPoint)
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
