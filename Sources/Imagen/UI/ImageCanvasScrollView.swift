import AppKit

enum HorizontalNavigationDirection: Equatable {
    case previous
    case next
}

struct HorizontalNavigationGesture {
    private var distance: CGFloat = 0
    private var didNavigate = false

    mutating func update(
        horizontalDelta: CGFloat,
        verticalDelta: CGFloat,
        threshold: CGFloat
    ) -> HorizontalNavigationDirection? {
        guard !didNavigate,
              abs(horizontalDelta) > abs(verticalDelta),
              horizontalDelta != 0
        else { return nil }

        distance += horizontalDelta
        guard abs(distance) >= threshold else { return nil }
        didNavigate = true
        return distance > 0 ? .next : .previous
    }

    mutating func reset() {
        distance = 0
        didNavigate = false
    }

    mutating func consume(_ event: NSEvent) -> HorizontalNavigationDirection? {
        guard event.momentumPhase.isEmpty else { return nil }

        let hasGesturePhase = !event.phase.isEmpty
        if event.phase.contains(.began) || !hasGesturePhase {
            reset()
        }
        let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 56 : 1
        let horizontalDelta = event.isDirectionInvertedFromDevice
            ? -event.scrollingDeltaX
            : event.scrollingDeltaX
        let direction = update(
            horizontalDelta: horizontalDelta,
            verticalDelta: event.scrollingDeltaY,
            threshold: threshold
        )
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) || !hasGesturePhase {
            reset()
        }
        return direction
    }
}

final class ImageCanvasScrollView: NSScrollView {
    var imagePointSize: CGSize = .zero
    var resizeWindow: (CGFloat) -> Bool = { _ in false }
    var magnificationChanged: (CGFloat) -> Void = { _ in }
    var navigateHorizontally: (HorizontalNavigationDirection) -> Void = { _ in }

    private var fittedMagnification: CGFloat = 1
    private var accumulatedMagnificationFactor: CGFloat = 1
    private var horizontalNavigationGesture = HorizontalNavigationGesture()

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
        if wasFitted, imagePointSize != .zero {
            fitImage()
        }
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
            horizontalNavigationGesture.reset()
            super.scrollWheel(with: event)
            return
        }
        if let direction = horizontalNavigationGesture.consume(event) {
            navigateHorizontally(direction)
        }
    }

    func fitImage() {
        guard imagePointSize.width > 0, imagePointSize.height > 0 else { return }
        let viewport = contentSize
        guard viewport.width > 0, viewport.height > 0 else { return }

        let scale = ImageDisplayGeometry.fittedMagnification(
            imageSize: imagePointSize,
            viewport: viewport
        )
        minMagnification = min(scale, 0.05)
        maxMagnification = max(16, 1 / max(scale, 0.01))
        fittedMagnification = scale
        setCanvasMagnification(scale, centeredAt: imageCenter)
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

        if resizeWindow(factor) {
            fitImage()
        } else {
            changeMagnification(by: factor, centeredAt: center)
        }
    }

    func changeMagnification(by factor: CGFloat, centeredAt point: CGPoint? = nil) {
        let center = point ?? CGPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY)
        let next = min(max(magnification * factor, minMagnification), maxMagnification)
        setCanvasMagnification(next, centeredAt: center)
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
