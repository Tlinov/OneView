import AppKit

@MainActor
protocol ImageCanvasWindowTargetResponding: AnyObject {
    func imageCanvasWindowTargetDidChange(isActive: Bool)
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
    private enum MagnificationMode {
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

    private var fittedMagnification: CGFloat = 1
    private(set) var presentationMagnification: CGFloat = 1
    private var magnificationMode: MagnificationMode = .fitted
    private var windowTarget: ImageCanvasWindowTarget?
    private var magnificationGesture = MagnificationGestureAccumulator()
    private var scrollGestureRouter = MediaScrollGestureRouter()
    private var pendingMagnificationNotification = false
    var deferredMagnificationState = ImageCanvasDeferredMagnificationState()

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

    private var windowTargetViewport: CGSize? {
        windowTarget?.viewport
    }

    override package var mouseDownCanMoveWindow: Bool {
        true
    }

    override package func layout() {
        super.layout()
        synchronizeDeferredLayoutOwner()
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
            beginDeferredDocumentMagnification()
        }
        let factor = magnificationGesture.consume(
            phase: phase,
            magnification: magnification
        )
        if let factor {
            zoom(by: factor, centeredAt: point)
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            endDeferredDocumentMagnification()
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
}

extension ImageCanvasScrollView {
    func fitImage(viewport: CGSize? = nil) {
        if let viewport, viewportMatchesContentSize(viewport) {
            setWindowTargetViewport(nil)
        } else {
            setWindowTargetViewport(viewport)
        }
        reconcileWindowTargetViewport()
        magnificationMode = .fitted
        applyFittedMagnification(viewport: windowTargetViewport)
        updateDocumentFrameForWindowTransition()
    }

    func showActualSize() {
        setCustomMagnification(1, centeredAt: imageCenter)
    }

    func toggleActualSize() {
        if abs(presentationMagnification - 1) < 0.01 {
            fitImage()
        } else {
            showActualSize()
        }
    }

    func zoom(by factor: CGFloat, centeredAt point: CGPoint? = nil) {
        guard factor.isFinite, factor > 0, factor != 1 else { return }
        let ownsDeferredTransform = beginDeferredDocumentMagnification()
        defer {
            if ownsDeferredTransform {
                endDeferredDocumentMagnification()
            }
        }
        let center = point ?? CGPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY)
        let coupledMagnification = ImageDisplayGeometry.coveringMagnification(
            imageSize: imagePointSize,
            viewport: windowTargetViewport ?? contentSize
        )
        let coupledTolerance = magnificationTolerance(for: coupledMagnification)

        if factor > 1, presentationMagnification < coupledMagnification - coupledTolerance {
            setCustomMagnification(
                min(presentationMagnification * factor, coupledMagnification),
                centeredAt: center
            )
            return
        }
        if factor < 1, presentationMagnification > coupledMagnification + coupledTolerance {
            setCustomMagnification(
                max(presentationMagnification * factor, coupledMagnification),
                centeredAt: center
            )
            return
        }

        if let plan = windowScaler.plan(factor) {
            prepareWindowResize(viewport: plan.contentSize, centeredAt: center)
            layoutSubtreeIfNeeded()
            guard let transition = windowScaler.commit(plan) else {
                restoreCurrentWindowViewport(centeredAt: center)
                return
            }
            prepareWindowResize(viewport: transition.contentSize, centeredAt: center)
            reconcileWindowTargetViewport()
            updateDocumentFrameForWindowTransition()
        } else if factor > 1 {
            changeMagnification(by: factor, centeredAt: center)
        }
    }

    private func prepareWindowResize(viewport: CGSize, centeredAt point: CGPoint) {
        guard viewport.width > 0, viewport.height > 0 else { return }
        setWindowTargetViewport(viewport, kind: .preparedWindowResize)
        updateFittedMagnification(viewport: viewport)
        let targetMagnification = ImageDisplayGeometry.coveringMagnification(
            imageSize: imagePointSize,
            viewport: viewport
        )
        magnificationMode = abs(targetMagnification - fittedMagnification)
            <= magnificationTolerance(for: fittedMagnification) ? .fitted : .custom
        setCanvasMagnification(
            constrainedMagnification(targetMagnification),
            centeredAt: point
        )
        updateDocumentFrameForWindowTransition()
        documentView?.layoutSubtreeIfNeeded()
    }

    private func restoreCurrentWindowViewport(centeredAt point: CGPoint) {
        let viewport = contentSize
        if viewport.width > 0, viewport.height > 0 {
            prepareWindowResize(viewport: viewport, centeredAt: point)
        }
        setWindowTargetViewport(nil)
        updateDocumentFrameForWindowTransition()
    }

    func changeMagnification(by factor: CGFloat, centeredAt point: CGPoint? = nil) {
        let center = point ?? CGPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY)
        let next = constrainedMagnification(presentationMagnification * factor)
        setCustomMagnification(next, centeredAt: center)
    }

    func updateImagePointSize(_ size: CGSize) {
        synchronizeDeferredLayoutOwner()
        let safeSize = CGSize(width: max(size.width, 1), height: max(size.height, 1))
        guard imagePointSize != safeSize else { return }
        imagePointSize = safeSize
        if magnificationMode == .fitted {
            applyFittedMagnification(viewport: windowTargetViewport)
        } else {
            setCanvasMagnification(presentationMagnification, centeredAt: imageCenter)
        }
        updateDocumentFrameForWindowTransition()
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
        guard abs(presentationMagnification - fittedMagnification) > magnificationTolerance else {
            return
        }
        setCanvasMagnification(fittedMagnification, centeredAt: imageCenter)
    }

    private func viewportMatchesContentSize(_ viewport: CGSize) -> Bool {
        let tolerance = 0.5 / max(window?.backingScaleFactor ?? 1, 1)
        return abs(viewport.width - contentSize.width) <= tolerance
            && abs(viewport.height - contentSize.height) <= tolerance
    }

    private func reconcileWindowTargetViewport() {
        guard let windowTarget else { return }
        let displayChanged = windowTarget.visibleFrame != nil
            && window?.screen?.visibleFrame != windowTarget.visibleFrame
        if displayChanged {
            setWindowTargetViewport(nil)
            return
        }
        if viewportMatchesContentSize(windowTarget.viewport) {
            setWindowTargetViewport(nil)
        }
    }

    private func setWindowTargetViewport(
        _ viewport: CGSize?,
        kind: ImageCanvasWindowTargetKind = .animatedSurfaceDeformation
    ) {
        let wasDeformingSurface = windowTarget?.kind.deformsNativeSurface == true
        windowTarget = viewport.map {
            ImageCanvasWindowTarget(
                viewport: $0,
                visibleFrame: window?.screen?.visibleFrame,
                kind: kind
            )
        }
        let deformsSurface = windowTarget?.kind.deformsNativeSurface == true
        if wasDeformingSurface != deformsSurface {
            (documentView as? ImageCanvasWindowTargetResponding)?
                .imageCanvasWindowTargetDidChange(isActive: deformsSurface)
        }
    }

    private func updateDocumentFrameForWindowTransition() {
        guard let documentView, imagePointSize.width > 0, imagePointSize.height > 0 else { return }
        synchronizeDeferredLayoutOwner()
        let frameSize: CGSize
        if contentScalingMode == .documentResize {
            let followsWindowTarget = windowTarget != nil
                && !deferredMagnificationState.isLiveTransformActive
                && contentSize.width > 0
                && contentSize.height > 0
            if followsWindowTarget {
                frameSize = switch windowTarget?.kind {
                case .preparedWindowResize:
                    windowTarget?.viewport ?? contentSize
                case .animatedSurfaceDeformation, nil:
                    contentSize
                }
            } else {
                let layoutMagnification = deferredDocumentScaling == nil
                    ? presentationMagnification
                    : deferredMagnificationState.layoutMagnification
                    ?? deferredDocumentScaling?.imageCanvasLayoutMagnification
                    ?? presentationMagnification
                frameSize = CGSize(
                    width: imagePointSize.width * layoutMagnification,
                    height: imagePointSize.height * layoutMagnification
                )
            }
        } else if windowTarget != nil, contentSize.width > 0, contentSize.height > 0 {
            let scale = max(magnification, 0.001)
            frameSize = CGSize(
                width: contentSize.width / scale,
                height: contentSize.height / scale
            )
        } else {
            frameSize = imagePointSize
        }
        if documentView.frame.size != frameSize {
            documentView.frame.size = frameSize
        }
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
        let next = constrainedMagnification(magnification)
        switch contentScalingMode {
        case .scrollViewMagnification:
            presentationMagnification = next
            setMagnification(next, centeredAt: point)
        case .documentResize:
            if deferredMagnificationState.isLiveTransformActive, deferredDocumentScaling != nil {
                updateDeferredDocumentMagnification(to: next, centeredAt: point)
            } else {
                resizeDocument(to: next, centeredAt: point)
            }
        }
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
            magnificationChanged(presentationMagnification)
        }
    }

    private func setCustomMagnification(_ magnification: CGFloat, centeredAt point: CGPoint) {
        magnificationMode = .custom
        setCanvasMagnification(magnification, centeredAt: point)
    }

    private var imageCenter: CGPoint {
        switch contentScalingMode {
        case .scrollViewMagnification:
            CGPoint(x: imagePointSize.width / 2, y: imagePointSize.height / 2)
        case .documentResize:
            CGPoint(
                x: imagePointSize.width * presentationMagnification / 2,
                y: imagePointSize.height * presentationMagnification / 2
            )
        }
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

    private func resizeDocument(to magnification: CGFloat, centeredAt point: CGPoint) {
        let oldSize = documentView?.frame.size ?? CGSize(
            width: imagePointSize.width * presentationMagnification,
            height: imagePointSize.height * presentationMagnification
        )
        let visible = documentVisibleRect
        let sourceAnchor = CGPoint(
            x: oldSize.width > 0 ? point.x / oldSize.width : 0.5,
            y: oldSize.height > 0 ? point.y / oldSize.height : 0.5
        )
        let viewportAnchor = CGPoint(
            x: visible.width > 0 ? (point.x - visible.minX) / visible.width : 0.5,
            y: visible.height > 0 ? (point.y - visible.minY) / visible.height : 0.5
        )

        presentationMagnification = magnification
        if deferredDocumentScaling != nil {
            deferredMagnificationState.layoutMagnification = magnification
        }
        updateDocumentFrameForWindowTransition()
        let targetPoint = CGPoint(
            x: (documentView?.frame.width ?? oldSize.width) * sourceAnchor.x,
            y: (documentView?.frame.height ?? oldSize.height) * sourceAnchor.y
        )
        applyDocumentMagnification(centeredAt: targetPoint)
        guard windowTarget == nil else { return }

        var bounds = contentView.bounds
        bounds.origin = CGPoint(
            x: targetPoint.x - bounds.width * viewportAnchor.x,
            y: targetPoint.y - bounds.height * viewportAnchor.y
        )
        bounds = contentView.constrainBoundsRect(bounds)
        contentView.scroll(to: bounds.origin)
        reflectScrolledClipView(contentView)
    }

    private func applyDocumentMagnification(centeredAt point: CGPoint) {
        guard contentScalingMode == .documentResize else { return }
        (documentView as? ImageCanvasDocumentScaling)?.imageCanvasSetMagnification(
            presentationMagnification,
            centeredAt: point
        )
    }

    func setDeferredPresentationMagnification(_ magnification: CGFloat) {
        presentationMagnification = magnification
    }

    func deferredMagnificationTolerance(for reference: CGFloat) -> CGFloat {
        magnificationTolerance(for: reference)
    }

    var hasActiveWindowTarget: Bool {
        windowTarget != nil
    }
}

private extension ImageCanvasScrollView {
    private func hasUsableScrollRange(along axis: MediaScrollAxis) -> Bool {
        guard windowTarget == nil,
              imagePointSize.width > 0,
              imagePointSize.height > 0
        else { return false }
        let visibleSize = documentVisibleRect.size
        let documentSize = contentScalingMode == .documentResize
            ? documentView?.frame.size ?? .zero
            : imagePointSize
        switch axis {
        case .horizontal:
            return documentSize.width > visibleSize.width + scrollTolerance
        case .vertical:
            return documentSize.height > visibleSize.height + scrollTolerance
        }
    }

    private func viewportCanConsume(_ intent: MediaGestureIntent) -> Bool {
        let axis = intent.axis
        guard hasUsableScrollRange(along: axis) else { return false }
        let origin = contentView.bounds.origin
        let documentExtent = max(
            documentView?.frame.width ?? 0,
            documentView?.frame.height ?? 0,
            documentVisibleRect.width,
            documentVisibleRect.height,
            1
        )
        let proposedOrigin = ScrollViewportGeometry.proposedOrigin(
            horizontalDelta: axis == .horizontal
                ? intent.deviceDelta * documentExtent * max(magnification, 1)
                : 0,
            verticalDelta: axis == .vertical
                ? intent.deviceDelta * documentExtent * max(magnification, 1)
                : 0,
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
        scrollTolerance
    }
}
