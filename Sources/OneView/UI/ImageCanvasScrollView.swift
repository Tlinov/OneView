import AppKit
import QuartzCore

@MainActor
private final class MagnificationDisplayLinkTarget: NSObject {
    weak var owner: ImageCanvasScrollView?

    init(owner: ImageCanvasScrollView) {
        self.owner = owner
    }

    @objc func displayLinkDidFire(_ displayLink: CADisplayLink) {
        guard let owner else {
            displayLink.invalidate()
            return
        }
        owner.flushMagnificationGesture()
    }
}

@MainActor
protocol ImageCanvasWindowTargetResponding: AnyObject {
    func imageCanvasWindowSurfaceTransitionDidChange(
        _ change: ImageCanvasWindowSurfaceTransitionChange
    )
}

@MainActor
protocol ImageCanvasDocumentScaling: AnyObject {
    func imageCanvasSetMagnification(_ magnification: CGFloat, centeredAt point: CGPoint)
}

@MainActor
protocol ImageCanvasRotatable: AnyObject {
    func imageCanvasSetQuarterTurns(_ quarterTurns: Int)
}

enum CanvasContentScalingMode {
    case scrollViewMagnification
    case documentResize
}

package final class ImageCanvasScrollView: NSScrollView, CommandScrollZoomTarget {
    enum MagnificationMode {
        case fitted
        case custom
    }

    var baseImagePointSize: CGSize = .zero
    var isApplyingInternalPointSize = false
    var imagePointSize: CGSize = .zero {
        didSet {
            if !isApplyingInternalPointSize {
                baseImagePointSize = imagePointSize
            }
        }
    }

    package internal(set) var quarterTurns: Int = 0
    var rotationChanged: ((Int) -> Void)?
    var rotationGesture = RotationGestureAccumulator()
    var contentScalingMode = CanvasContentScalingMode.scrollViewMagnification {
        didSet {
            guard contentScalingMode != oldValue else { return }
            presentationMagnification = magnification
            if contentScalingMode == .documentResize, magnification != 1 {
                setMagnification(1, centeredAt: imageCenter)
            }
            updateDocumentFrameForWindowTransition()
            applyDocumentMagnification(centeredAt: imageCenter)
        }
    }

    var windowScaler = ViewerWindowScaler.inert
    var singleClick: () -> Void = {}
    var magnificationChanged: (CGFloat) -> Void = { _ in }
    var backingScaleChanged: (CGFloat) -> Void = { _ in }
    var navigateHorizontally: (NavigationDirection) -> Void = { _ in }
    var navigatePagesVertically: ((NavigationDirection) -> Void)?

    var canNavigateHorizontally: (NavigationDirection) -> Bool = { _ in true }
    var canNavigatePagesVertically: (NavigationDirection) -> Bool = { _ in true }
    var horizontalNavigationEnabled = true
    var verticalPageNavigationEnabled = true

    var fittedMagnification: CGFloat = 1
    var presentationMagnification: CGFloat = 1
    var magnificationMode: MagnificationMode = .fitted
    var windowTarget: ImageCanvasWindowTarget?
    var windowTargetRevision: UInt64 = 0
    var magnificationGesture = MagnificationGestureAccumulator()
    var pendingMagnificationGestureFactor: CGFloat = 1
    var pendingMagnificationGestureCenter: CGPoint?
    var magnificationDisplayLink: CADisplayLink?
    var magnificationGestureIsActive = false
    var deferredWindowZoomState: ImageCanvasDeferredWindowZoomState?
    var deferredWindowZoomRevision: UInt64 = 0
    var deferredWindowCommitTask: Task<Void, Never>?
    private lazy var magnificationDisplayLinkTarget =
        MagnificationDisplayLinkTarget(owner: self)
    private let commandScrollZoom = CommandScrollZoom()
    var scrollGestureRouter = MediaScrollGestureRouter()
    var pendingMagnificationNotification = false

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

    var windowTargetViewport: CGSize? {
        windowTarget?.viewport
    }

    override package var mouseDownCanMoveWindow: Bool {
        true
    }

    override package func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        if let canvas = documentView as? SVGCanvasView { canvas.staticDrawing.update(in: canvas) }
    }

    override package func layout() {
        super.layout()
        if let state = deferredWindowZoomState {
            if documentView.map(ObjectIdentifier.init) != state.owner {
                cancelDeferredWindowZoom()
            }
        }
        reconcileWindowTargetViewport()
        if magnificationMode == .fitted, imagePointSize != .zero {
            applyFittedMagnification(viewport: windowTargetViewport)
        }
        updateDocumentFrameForWindowTransition()
    }

    override package func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        backingScaleChanged(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1)
        magnificationChanged(presentationMagnification)
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        commandScrollZoom.observe(self)
    }

    override package func magnify(with event: NSEvent) {
        let center = documentPoint(for: event)
        handleMagnificationGesture(
            phase: event.phase,
            magnification: event.magnification,
            centeredAt: center
        )
    }

    override package func smartMagnify(with event: NSEvent) {
        toggleActualSize(centeredAt: documentPoint(for: event))
    }

    override package func rotate(with event: NSEvent) {
        handleRotationGesture(
            phase: event.phase,
            rotation: CGFloat(event.rotation)
        )
    }

    func handleRotationGesture(
        phase: NSEvent.Phase,
        rotation: CGFloat
    ) {
        guard let direction = rotationGesture.consume(
            phase: phase,
            rotation: rotation
        ) else { return }
        switch direction {
        case .counterClockwise:
            rotateLeft()
        case .clockwise:
            rotateRight()
        }
    }

    func documentPoint(for event: NSEvent) -> CGPoint? {
        guard let documentView,
              event.window != nil || event.locationInWindow != .zero
        else { return nil }
        let point = documentView.convert(event.locationInWindow, from: nil)
        return documentView.bounds.contains(point) ? point : nil
    }

    func handleMagnificationGesture(
        phase: NSEvent.Phase,
        magnification: CGFloat,
        centeredAt point: CGPoint?
    ) {
        if phase.contains(.began) {
            magnificationGestureIsActive = true
            resumeDeferredWindowZoom()
            beginMagnificationDisplayPacing()
        }
        let factor = magnificationGesture.consume(
            phase: phase,
            magnification: magnification
        )
        if let factor {
            if phase.contains(.began) {
                // Commit the first useful packet immediately. Subsequent raw
                // packets are collapsed to one geometry commit per display so
                // WebKit never accumulates invisible resize work behind the
                // user's fingers.
                zoom(by: factor, centeredAt: point)
            } else {
                enqueueMagnificationGesture(factor: factor, centeredAt: point)
            }
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            flushMagnificationGesture()
            endMagnificationDisplayPacing()
            magnificationGestureIsActive = false
            confirmAndCommitDeferredWindowZoom()
            if let canvas = documentView as? SVGCanvasView { canvas.staticDrawing.update(in: canvas) }
        }
    }

    private func beginMagnificationDisplayPacing() {
        pendingMagnificationGestureFactor = 1
        pendingMagnificationGestureCenter = nil
        guard magnificationDisplayLink == nil else { return }
        let link = displayLink(
            target: magnificationDisplayLinkTarget,
            selector: #selector(MagnificationDisplayLinkTarget.displayLinkDidFire(_:))
        )
        link.add(to: .main, forMode: .common)
        magnificationDisplayLink = link
    }

    private func enqueueMagnificationGesture(factor: CGFloat, centeredAt point: CGPoint?) {
        pendingMagnificationGestureFactor = min(
            max(pendingMagnificationGestureFactor * factor, 0.1),
            10
        )
        if let point {
            pendingMagnificationGestureCenter = point
        }
    }

    func flushMagnificationGesture() {
        let factor = pendingMagnificationGestureFactor
        guard abs(factor - 1) >= 0.002 else { return }
        let center = pendingMagnificationGestureCenter
        pendingMagnificationGestureFactor = 1
        pendingMagnificationGestureCenter = nil
        zoom(by: factor, centeredAt: center)
    }

    private func endMagnificationDisplayPacing() {
        magnificationDisplayLink?.invalidate()
        magnificationDisplayLink = nil
        pendingMagnificationGestureFactor = 1
        pendingMagnificationGestureCenter = nil
    }

    func consumeCommandScroll(_ event: NSEvent) -> Bool {
        let consumed = commandScrollZoom.consume(event) { factor in
            let point = documentView?.convert(event.locationInWindow, from: nil)
            zoom(by: factor, centeredAt: point)
        }
        if consumed { scrollGestureRouter.reset() }
        return consumed
    }

    override package func scrollWheel(with event: NSEvent) {
        if consumeCommandScroll(event) { return }
        if let factor = MouseWheelZoomPolicy.factor(
            for: event,
            allowsUnmodifiedDiscreteWheel: navigatePagesVertically == nil
        ) {
            scrollGestureRouter.reset()
            zoom(by: factor, centeredAt: documentPoint(for: event))
            return
        }
        switch routeScrollGesture(event) {
        case .viewport:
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
            viewportCanConsume: { [weak self] intent in
                self?.viewportCanConsume(intent) == true
            },
            navigationIsAvailable: { [weak self] swipe in
                self?.navigationIsAvailable(swipe) == true
            }
        )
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
}

extension ImageCanvasScrollView {
    /// Retire the old camera before AppKit can lay out the next document.
    /// A swipe which already navigated still owns its trailing momentum.
    func endDocumentInteraction() {
        cancelDeferredWindowZoom()
        endMagnificationDisplayPacing()
        magnificationGesture.reset()
        magnificationGestureIsActive = false
        rotationGesture.reset()
        if !scrollGestureRouter.ownsNavigation { scrollGestureRouter.reset() }
        (contentView as? ImageCenteringClipView)?.cancelDocumentClick()
        setWindowTargetViewport(nil)
    }

    func replaceSVGDocument(_ canvas: SVGCanvasView) {
        guard documentView !== canvas else { return }
        endDocumentInteraction()
        quarterTurns = 0
        imagePointSize = .zero
        magnificationMode = .fitted
        fittedMagnification = 1
        presentationMagnification = canvas.intendedMagnification
        documentView = canvas
        contentView.scroll(to: contentView.constrainBoundsRect(CGRect(origin: .zero, size: contentSize)).origin)
    }
}
