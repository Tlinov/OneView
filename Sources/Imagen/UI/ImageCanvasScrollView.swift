import AppKit

final class ImageCanvasScrollView: NSScrollView {
    private enum MagnificationMode {
        case fitted
        case custom
    }

    private struct PointerPan {
        let locationInWindow: CGPoint
        let viewportOrigin: CGPoint
        let magnification: CGFloat
        let documentIsFlipped: Bool
    }

    var imagePointSize: CGSize = .zero
    var resizeWindow: (CGFloat) -> CGSize? = { _ in nil }
    var magnificationChanged: (CGFloat) -> Void = { _ in }
    var backingScaleChanged: (CGFloat) -> Void = { _ in }
    var navigateHorizontally: (NavigationDirection) -> Void = { _ in }
    var navigatePagesVertically: ((NavigationDirection) -> Void)?
    var canNavigateHorizontally: (NavigationDirection) -> Bool = { _ in true }
    var canNavigatePagesVertically: (NavigationDirection) -> Bool = { _ in true }
    var horizontalNavigationEnabled = true
    var verticalPageNavigationEnabled = true

    private var fittedMagnification: CGFloat = 1
    private var magnificationMode: MagnificationMode = .fitted
    private var windowZoomViewport: CGSize?
    private var magnificationGesture = MagnificationGestureAccumulator()
    private var scrollGestureRouter = MediaScrollGestureRouter()
    private var pendingMagnificationNotification = false
    private var pointerPan: PointerPan?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureCanvas()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureCanvas()
    }

    var allowsScrollPanning: Bool {
        hasUsableScrollRange(along: .horizontal) || hasUsableScrollRange(along: .vertical)
    }

    override func layout() {
        super.layout()
        if let windowZoomViewport, viewportMatchesContentSize(windowZoomViewport) {
            self.windowZoomViewport = nil
        }
        if magnificationMode == .fitted, imagePointSize != .zero {
            applyFittedMagnification(viewport: windowZoomViewport)
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        backingScaleChanged(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1)
        magnificationChanged(magnification)
    }

    override func magnify(with event: NSEvent) {
        guard let factor = magnificationGesture.consume(
            phase: event.phase,
            magnification: event.magnification
        ) else { return }
        let center = documentView?.convert(event.locationInWindow, from: nil)
        zoom(by: factor, centeredAt: center)
    }

    override func scrollWheel(with event: NSEvent) {
        switch routeScrollGesture(event) {
        case .native:
            super.scrollWheel(with: event)
        case let .navigate(.horizontal(direction)):
            navigateHorizontally(direction)
        case let .navigate(.vertical(direction)):
            navigatePagesVertically?(direction)
        case .suppress:
            break
        }
    }

    func routeScrollGesture(_ event: NSEvent) -> MediaScrollRoute {
        scrollGestureRouter.route(
            event,
            viewportCanConsume: { [weak self] axis, event in
                self?.viewportCanConsume(event, along: axis) == true
            },
            navigationIsAvailable: { [weak self] swipe in
                self?.navigationIsAvailable(swipe) == true
            }
        )
    }
}

extension ImageCanvasScrollView {
    func beginPointerPan(at locationInWindow: CGPoint) {
        pointerPan = PointerPan(
            locationInWindow: locationInWindow,
            viewportOrigin: contentView.bounds.origin,
            magnification: max(magnification, 0.01),
            documentIsFlipped: documentView?.isFlipped ?? false
        )
        scrollGestureRouter.reset()
    }

    func updatePointerPan(to locationInWindow: CGPoint) {
        guard let pointerPan else { return }
        let delta = CGPoint(
            x: (locationInWindow.x - pointerPan.locationInWindow.x) / pointerPan.magnification,
            y: (locationInWindow.y - pointerPan.locationInWindow.y) / pointerPan.magnification
        )
        let verticalDirection: CGFloat = pointerPan.documentIsFlipped ? 1 : -1
        setViewportOrigin(CGPoint(
            x: pointerPan.viewportOrigin.x - delta.x,
            y: pointerPan.viewportOrigin.y + delta.y * verticalDirection
        ))
    }

    func endPointerPan() {
        pointerPan = nil
    }

    private func setViewportOrigin(_ origin: CGPoint) {
        var bounds = contentView.bounds
        bounds.origin = origin
        contentView.scroll(to: contentView.constrainBoundsRect(bounds).origin)
        reflectScrolledClipView(contentView)
    }
}

extension ImageCanvasScrollView {
    func fitImage(viewport: CGSize? = nil) {
        windowZoomViewport = viewport
        magnificationMode = .fitted
        applyFittedMagnification(viewport: viewport)
    }

    func showActualSize() {
        setCustomMagnification(1, centeredAt: imageCenter)
    }

    func toggleActualSize() {
        if abs(magnification - 1) < 0.01 {
            fitImage()
        } else {
            showActualSize()
        }
    }

    func zoom(by factor: CGFloat, centeredAt point: CGPoint? = nil) {
        guard factor.isFinite, factor > 0, factor != 1 else { return }
        let center = point ?? CGPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY)
        let coupledMagnification = ImageDisplayGeometry.coveringMagnification(
            imageSize: imagePointSize,
            viewport: windowZoomViewport ?? contentSize
        )
        let coupledTolerance = magnificationTolerance(for: coupledMagnification)

        if factor > 1, magnification < coupledMagnification - coupledTolerance {
            setCustomMagnification(
                min(magnification * factor, coupledMagnification),
                centeredAt: center
            )
            return
        }
        if factor < 1, magnification > coupledMagnification + coupledTolerance {
            setCustomMagnification(
                max(magnification * factor, coupledMagnification),
                centeredAt: center
            )
            return
        }

        if let viewport = resizeWindow(factor) {
            windowZoomViewport = viewport
            updateFittedMagnification(viewport: viewport)
            let targetMagnification = ImageDisplayGeometry.coveringMagnification(
                imageSize: imagePointSize,
                viewport: viewport
            )
            magnificationMode = abs(targetMagnification - fittedMagnification)
                <= magnificationTolerance(for: fittedMagnification) ? .fitted : .custom
            setCanvasMagnification(
                constrainedMagnification(targetMagnification),
                centeredAt: center
            )
        } else if factor > 1 {
            changeMagnification(by: factor, centeredAt: center)
        }
    }

    func changeMagnification(by factor: CGFloat, centeredAt point: CGPoint? = nil) {
        let center = point ?? CGPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY)
        let next = constrainedMagnification(magnification * factor)
        setCustomMagnification(next, centeredAt: center)
    }

    func updateImagePointSize(_ size: CGSize) {
        let safeSize = CGSize(width: max(size.width, 1), height: max(size.height, 1))
        guard imagePointSize != safeSize else { return }
        imagePointSize = safeSize
        documentView?.frame.size = safeSize
        if magnificationMode == .fitted {
            applyFittedMagnification(viewport: windowZoomViewport)
        } else {
            setCanvasMagnification(magnification, centeredAt: imageCenter)
        }
    }

    @discardableResult
    private func updateFittedMagnification(viewport: CGSize? = nil) -> Bool {
        guard imagePointSize.width > 0, imagePointSize.height > 0 else { return false }
        let viewport = viewport ?? contentSize
        guard viewport.width > 0, viewport.height > 0 else { return false }

        let containedScale = ImageDisplayGeometry.fittedMagnification(
            imageSize: imagePointSize,
            viewport: viewport
        )
        let scale = ImageDisplayGeometry.pixelAlignedFittedMagnification(
            imageSize: imagePointSize,
            viewport: viewport,
            backingScale: window?.backingScaleFactor ?? 1
        )
        let coveringScale = ImageDisplayGeometry.coveringMagnification(
            imageSize: imagePointSize,
            viewport: viewport
        )
        minMagnification = min(containedScale, 0.05)
        maxMagnification = max(16, coveringScale * 16, 1 / max(scale, 0.01))
        fittedMagnification = scale
        return true
    }

    private func constrainedMagnification(_ magnification: CGFloat) -> CGFloat {
        min(max(magnification, minMagnification), maxMagnification)
    }

    private func applyFittedMagnification(viewport: CGSize? = nil) {
        guard updateFittedMagnification(viewport: viewport) else { return }
        guard abs(magnification - fittedMagnification) > magnificationTolerance else { return }
        setCanvasMagnification(fittedMagnification, centeredAt: imageCenter)
    }

    private func viewportMatchesContentSize(_ viewport: CGSize) -> Bool {
        let tolerance = 0.5 / max(window?.backingScaleFactor ?? 1, 1)
        return abs(viewport.width - contentSize.width) <= tolerance
            && abs(viewport.height - contentSize.height) <= tolerance
    }

    private func configureCanvas() {
        hasHorizontalScroller = false
        hasVerticalScroller = false
        drawsBackground = false
        backgroundColor = .clear
        allowsMagnification = true
        horizontalScrollElasticity = .automatic
        verticalScrollElasticity = .automatic
        automaticallyAdjustsContentInsets = false
        contentInsets = NSEdgeInsets()

        let clipView = ImageCenteringClipView()
        clipView.drawsBackground = false
        clipView.backgroundColor = .clear
        contentView = clipView
    }

    private func setCanvasMagnification(_ magnification: CGFloat, centeredAt point: CGPoint) {
        setMagnification(magnification, centeredAt: point)
        scheduleMagnificationNotification()
    }

    /// Пинч и живой ресайз дают десятки тиков за кадр — модель уведомляется
    /// один раз за проход main runloop, последним значением.
    private func scheduleMagnificationNotification() {
        guard !pendingMagnificationNotification else { return }
        pendingMagnificationNotification = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            pendingMagnificationNotification = false
            magnificationChanged(magnification)
        }
    }

    private func setCustomMagnification(_ magnification: CGFloat, centeredAt point: CGPoint) {
        magnificationMode = .custom
        setCanvasMagnification(magnification, centeredAt: point)
    }

    private var imageCenter: CGPoint {
        CGPoint(x: imagePointSize.width / 2, y: imagePointSize.height / 2)
    }

    private var magnificationTolerance: CGFloat {
        magnificationTolerance(for: fittedMagnification)
    }

    private func magnificationTolerance(for reference: CGFloat) -> CGFloat {
        let imageExtent = max(imagePointSize.width, imagePointSize.height, 1)
        let backingScale = max(window?.backingScaleFactor ?? 1, 1)
        let halfPixel = 0.5 / (imageExtent * backingScale)
        let floatingPointNoise = max(abs(reference), 1) * CGFloat.ulpOfOne * 16
        return max(halfPixel, floatingPointNoise)
    }
}

private extension ImageCanvasScrollView {
    private func hasUsableScrollRange(along axis: MediaScrollAxis) -> Bool {
        guard imagePointSize.width > 0, imagePointSize.height > 0 else { return false }
        let visibleSize = documentVisibleRect.size
        switch axis {
        case .horizontal:
            return imagePointSize.width > visibleSize.width + scrollTolerance
        case .vertical:
            return imagePointSize.height > visibleSize.height + scrollTolerance
        }
    }

    private func viewportCanConsume(_ event: NSEvent, along axis: MediaScrollAxis) -> Bool {
        guard hasUsableScrollRange(along: axis) else { return false }
        let origin = contentView.bounds.origin
        let proposedOrigin = ScrollViewportGeometry.proposedOrigin(
            for: event,
            from: origin,
            magnification: magnification,
            documentIsFlipped: documentView?.isFlipped == true
        )
        var proposedBounds = contentView.bounds
        proposedBounds.origin = proposedOrigin
        let constrained = contentView.constrainBoundsRect(proposedBounds).origin
        switch axis {
        case .horizontal:
            return abs(constrained.x - origin.x) > movementTolerance
        case .vertical:
            return abs(constrained.y - origin.y) > movementTolerance
        }
    }

    private func navigationIsAvailable(_ swipe: NavigationSwipe) -> Bool {
        switch swipe {
        case let .horizontal(direction):
            horizontalNavigationEnabled && canNavigateHorizontally(direction)
        case let .vertical(direction):
            verticalPageNavigationEnabled
                && navigatePagesVertically != nil
                && canNavigatePagesVertically(direction)
        }
    }

    private var scrollTolerance: CGFloat {
        1 / max(
            magnification * (window?.backingScaleFactor ?? 1),
            0.01
        )
    }

    private var movementTolerance: CGFloat {
        max(
            max(abs(contentView.bounds.origin.x), abs(contentView.bounds.origin.y), 1)
                * CGFloat.ulpOfOne * 64,
            1e-8
        )
    }
}

private final class ImageCenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposedBounds)
        guard let documentView else { return bounds }

        if documentView.frame.width < bounds.width {
            bounds.origin.x = -(bounds.width - documentView.frame.width) / 2
        }
        if documentView.frame.height < bounds.height {
            bounds.origin.y = -(bounds.height - documentView.frame.height) / 2
        }
        return bounds
    }
}
