import AppKit

final class ImageCanvasScrollView: NSScrollView {
    private enum ScrollAxis {
        case horizontal
        case vertical
    }

    private enum MagnificationMode {
        case fitted
        case custom
    }

    var imagePointSize: CGSize = .zero
    var resizeWindow: (CGFloat) -> CGSize? = { _ in nil }
    var magnificationChanged: (CGFloat) -> Void = { _ in }
    var backingScaleChanged: (CGFloat) -> Void = { _ in }
    var navigateHorizontally: (NavigationDirection) -> Void = { _ in }
    var navigatePagesVertically: ((NavigationDirection) -> Void)?

    private var fittedMagnification: CGFloat = 1
    private var magnificationMode: MagnificationMode = .fitted
    private var windowZoomViewport: CGSize?
    private var accumulatedMagnificationFactor: CGFloat = 1
    private var mediaNavigationGesture = MediaNavigationGesture()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureCanvas()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureCanvas()
    }

    var allowsScrollPanning: Bool {
        canPan(along: .horizontal) || canPan(along: .vertical)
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
        if event.phase.contains(.began) {
            accumulatedMagnificationFactor = 1
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            accumulatedMagnificationFactor = 1
            return
        }

        let eventFactor = min(max(1 + event.magnification, 0.1), 10)
        accumulatedMagnificationFactor = min(
            max(accumulatedMagnificationFactor * eventFactor, 0.1),
            10
        )
        guard abs(accumulatedMagnificationFactor - 1) >= 0.002 else { return }

        let factor = accumulatedMagnificationFactor
        accumulatedMagnificationFactor = 1
        let center = documentView?.convert(event.locationInWindow, from: nil)
        zoom(by: factor, centeredAt: center)
    }

    override func scrollWheel(with event: NSEvent) {
        if let intent = MediaNavigationGesture.intent(for: event), canScroll(intent) {
            mediaNavigationGesture.reset()
            super.scrollWheel(with: event)
            constrainViewportToDocument()
            return
        }
        switch mediaNavigationGesture.consume(event) {
        case let .horizontal(direction):
            navigateHorizontally(direction)
        case let .vertical(direction):
            navigatePagesVertically?(direction)
        case nil:
            break
        }
    }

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

        let previousMode = magnificationMode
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
        } else {
            magnificationMode = previousMode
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
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .none
        automaticallyAdjustsContentInsets = false
        contentInsets = NSEdgeInsets()

        let clipView = ImageCenteringClipView()
        clipView.drawsBackground = false
        clipView.backgroundColor = .clear
        contentView = clipView
    }

    private func setCanvasMagnification(_ magnification: CGFloat, centeredAt point: CGPoint) {
        setMagnification(magnification, centeredAt: point)
        magnificationChanged(magnification)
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
    private func canPan(along axis: ScrollAxis) -> Bool {
        guard imagePointSize.width > 0, imagePointSize.height > 0 else { return false }
        let visibleSize = documentVisibleRect.size
        switch axis {
        case .horizontal:
            return imagePointSize.width > visibleSize.width + scrollTolerance
        case .vertical:
            return imagePointSize.height > visibleSize.height + scrollTolerance
        }
    }

    private func canScroll(_ intent: NavigationSwipe) -> Bool {
        guard let documentView else { return false }
        let visible = documentVisibleRect
        let document = documentView.bounds
        switch intent {
        case .horizontal(.next):
            return canPan(along: .horizontal) && visible.maxX < document.maxX - scrollTolerance
        case .horizontal(.previous):
            return canPan(along: .horizontal) && visible.minX > document.minX + scrollTolerance
        case .vertical(.next):
            return canPan(along: .vertical) && visible.maxY < document.maxY - scrollTolerance
        case .vertical(.previous):
            return canPan(along: .vertical) && visible.minY > document.minY + scrollTolerance
        }
    }

    private var scrollTolerance: CGFloat {
        1 / max(
            magnification * (window?.backingScaleFactor ?? 1),
            0.01
        )
    }

    private func constrainViewportToDocument() {
        let constrained = contentView.constrainBoundsRect(contentView.bounds)
        guard constrained.origin != contentView.bounds.origin else { return }
        contentView.scroll(to: constrained.origin)
        reflectScrolledClipView(contentView)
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
