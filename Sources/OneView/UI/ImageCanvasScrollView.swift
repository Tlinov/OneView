import AppKit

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

enum CanvasContentScalingMode {
    case scrollViewMagnification
    case documentResize
}

package final class ImageCanvasScrollView: NSScrollView {
    enum MagnificationMode {
        case fitted
        case custom
    }

    var imagePointSize: CGSize = .zero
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
    var scrollGestureRouter = MediaScrollGestureRouter()
    var pendingMagnificationNotification = false
    var magnificationTransactionState = ImageCanvasMagnificationTransactionState()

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

    override package func layout() {
        super.layout()
        synchronizeMagnificationTransactionOwner()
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

    override package func magnify(with event: NSEvent) {
        let center = documentView?.convert(event.locationInWindow, from: nil)
        handleMagnificationGesture(
            phase: event.phase,
            magnification: event.magnification,
            centeredAt: center
        )
    }

    func handleMagnificationGesture(
        phase: NSEvent.Phase,
        magnification: CGFloat,
        centeredAt point: CGPoint?
    ) {
        if phase.contains(.began) {
            beginDocumentMagnificationTransaction()
        }
        let factor = magnificationGesture.consume(
            phase: phase,
            magnification: magnification
        )
        if let factor {
            scheduleMagnificationStep(factor: factor, centeredAt: point)
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            endDocumentMagnificationTransaction()
        }
    }

    private func scheduleMagnificationStep(factor: CGFloat, centeredAt point: CGPoint?) {
        let documentPoint = point
            ?? CGPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY)
        guard let scheduler = magnificationStepScheduler else {
            zoom(by: factor, centeredAt: documentPoint)
            return
        }
        let pointInWindow = documentView?.convert(documentPoint, to: nil)
        let anchor = ImageCanvasMagnificationAnchor(
            screenPoint: pointInWindow.flatMap { window?.convertPoint(toScreen: $0) },
            documentPoint: documentPoint
        )
        scheduler.imageCanvasScheduleMagnificationStep(
            factor: factor,
            anchor: anchor
        ) { [weak self] admittedFactor, admittedAnchor in
            guard let self else { return }
            let admittedDocumentPoint: CGPoint = if let screenPoint = admittedAnchor.screenPoint {
                if let window, let documentView {
                    documentView.convert(
                        window.convertPoint(fromScreen: screenPoint),
                        from: nil
                    )
                } else {
                    admittedAnchor.documentPoint
                }
            } else {
                admittedAnchor.documentPoint
            }
            zoom(by: admittedFactor, centeredAt: admittedDocumentPoint)
        }
    }

    override package func scrollWheel(with event: NSEvent) {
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
