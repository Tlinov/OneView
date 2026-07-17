import AppKit

final class ImageCanvasScrollView: NSScrollView {
    private struct PendingWindowZoom {
        let magnification: CGFloat
        let center: CGPoint
    }

    var imagePointSize: CGSize = .zero
    var resizeWindow: (CGFloat) -> Bool = { _ in false }
    var magnificationChanged: (CGFloat) -> Void = { _ in }
    var backingScaleChanged: (CGFloat) -> Void = { _ in }
    var navigateHorizontally: (NavigationDirection) -> Void = { _ in }
    var navigatePagesVertically: ((NavigationDirection) -> Void)?

    private var fittedMagnification: CGFloat = 1
    private var accumulatedMagnificationFactor: CGFloat = 1
    private var mediaNavigationGesture = MediaNavigationGesture()
    private var pendingWindowZoom: PendingWindowZoom?
    private var isResizingWindowForZoom = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureCanvas()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureCanvas()
    }

    var allowsScrollPanning: Bool {
        magnification > fittedMagnification + magnificationTolerance
    }

    override func layout() {
        let wasFitted = isAtFittedMagnification
        super.layout()
        if let pendingWindowZoom {
            updateFittedMagnification()
            setCanvasMagnification(
                pendingWindowZoom.magnification,
                centeredAt: pendingWindowZoom.center
            )
            if !isResizingWindowForZoom {
                self.pendingWindowZoom = nil
            }
        } else if wasFitted, imagePointSize != .zero {
            fitImage()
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
        guard !allowsScrollPanning else {
            mediaNavigationGesture.reset()
            super.scrollWheel(with: event)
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

    func fitImage() {
        guard updateFittedMagnification() else { return }
        setCanvasMagnification(fittedMagnification, centeredAt: imageCenter)
    }

    func showActualSize() {
        setCanvasMagnification(1, centeredAt: imageCenter)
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

        if factor > 1, magnification < fittedMagnification - magnificationTolerance {
            setCanvasMagnification(min(magnification * factor, fittedMagnification), centeredAt: center)
            return
        }
        if factor < 1, magnification > fittedMagnification + magnificationTolerance {
            setCanvasMagnification(max(magnification * factor, fittedMagnification), centeredAt: center)
            return
        }

        let targetMagnification = constrainedMagnification(magnification * factor)
        let currentMagnification = magnification
        pendingWindowZoom = PendingWindowZoom(
            magnification: targetMagnification,
            center: center
        )
        setCanvasMagnification(targetMagnification, centeredAt: center)
        isResizingWindowForZoom = true
        let didResizeWindow = resizeWindow(factor)
        isResizingWindowForZoom = false
        if didResizeWindow {
            needsLayout = true
        } else {
            pendingWindowZoom = nil
            if factor < 1 {
                setCanvasMagnification(currentMagnification, centeredAt: center)
            }
        }
    }

    func changeMagnification(by factor: CGFloat, centeredAt point: CGPoint? = nil) {
        let center = point ?? CGPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY)
        let next = constrainedMagnification(magnification * factor)
        setCanvasMagnification(next, centeredAt: center)
    }

    func updateImagePointSize(_ size: CGSize) {
        let safeSize = CGSize(width: max(size.width, 1), height: max(size.height, 1))
        guard imagePointSize != safeSize else { return }
        let wasFitted = isAtFittedMagnification
        imagePointSize = safeSize
        documentView?.frame.size = safeSize
        if wasFitted {
            fitImage()
        } else {
            setCanvasMagnification(magnification, centeredAt: imageCenter)
        }
    }

    @discardableResult
    private func updateFittedMagnification() -> Bool {
        guard imagePointSize.width > 0, imagePointSize.height > 0 else { return false }
        let viewport = contentSize
        guard viewport.width > 0, viewport.height > 0 else { return false }

        let scale = ImageDisplayGeometry.fittedMagnification(
            imageSize: imagePointSize,
            viewport: viewport
        )
        minMagnification = min(scale, 0.05)
        maxMagnification = max(16, 1 / max(scale, 0.01))
        fittedMagnification = scale
        return true
    }

    private func constrainedMagnification(_ magnification: CGFloat) -> CGFloat {
        min(max(magnification, minMagnification), maxMagnification)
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

    private var imageCenter: CGPoint {
        CGPoint(x: imagePointSize.width / 2, y: imagePointSize.height / 2)
    }

    private var magnificationTolerance: CGFloat {
        max(0.0001, fittedMagnification * 0.002)
    }

    private var isAtFittedMagnification: Bool {
        abs(magnification - fittedMagnification) <= magnificationTolerance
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
