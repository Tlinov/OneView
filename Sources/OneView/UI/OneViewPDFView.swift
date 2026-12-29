import AppKit
@preconcurrency import PDFKit

final class OneViewPDFView: PDFView {
    weak var owner: PDFPresentationController?
    var loadingRevision: UInt64 = 0
    var onDisplayCycle: ((UInt64) -> Void)?
    var navigateHorizontally: (NavigationDirection) -> Void = { _ in }
    var canNavigateHorizontally: (NavigationDirection) -> Bool = { _ in false }
    var horizontalNavigationEnabled = true
    private let commandScrollZoom = CommandScrollZoom()
    var scrollRouter = MediaScrollGestureRouter()
    private var rotationGesture = RotationGestureAccumulator()
    lazy var smoothWheelScroll = SmoothWheelScrollAnimator(hostView: self) { [weak self] deltaY in
        self?.owner?.applySmoothScrollStep(screenDeltaY: deltaY) == true
    }

    private var eventMonitor: Any?
    private weak var observedScrollView: NSScrollView?
    private var scrollerObservations: [NSKeyValueObservation] = []
    private var applyingViewportPolicy = false
    var isInteractive = false

    var nativeScrollView: NSScrollView? {
        documentView?.enclosingScrollView
    }

    override func layoutDocumentView() {
        super.layoutDocumentView()
        applyScrollerlessViewport()
    }

    override func layout() {
        super.layout()
        applyScrollerlessViewport()
    }

    private func applyScrollerlessViewport() {
        guard !applyingViewportPolicy else { return }
        applyingViewportPolicy = true
        defer { applyingViewportPolicy = false }
        guard let scroll = nativeScrollView else {
            stopObservingViewport()
            return
        }
        observeViewport(in: scroll)
        // Legacy scrollers change the clip frame, which asks PDFKit to enable
        // them again. Overlay topology leaves the native viewport unchanged.
        if scroll.scrollerStyle != .overlay { scroll.scrollerStyle = .overlay }
        if scroll.automaticallyAdjustsContentInsets { scroll.automaticallyAdjustsContentInsets = false }
        let insets = scroll.contentInsets
        if insets.top != 0 || insets.left != 0 || insets.bottom != 0 || insets.right != 0 {
            scroll.contentInsets = NSEdgeInsets()
        }
        if scroll.hasHorizontalScroller { scroll.hasHorizontalScroller = false }
        if scroll.hasVerticalScroller { scroll.hasVerticalScroller = false }
    }

    private func observeViewport(in scroll: NSScrollView) {
        guard observedScrollView !== scroll else { return }
        stopObservingViewport()
        observedScrollView = scroll
        // PDFKit also changes these flags during scroll reflection and zoom,
        // outside PDFView.layout. Observe the current native viewport only.
        for keyPath in [\NSScrollView.hasHorizontalScroller, \NSScrollView.hasVerticalScroller] {
            scrollerObservations.append(scroll.observe(keyPath, options: [.new]) { [weak self] scroll, change in
                guard change.newValue == true else { return }
                MainActor.assumeIsolated {
                    guard let view = self,
                          view.observedScrollView === scroll, view.nativeScrollView === scroll
                    else { return }
                    view.applyScrollerlessViewport()
                }
            })
        }
    }

    func stopObservingViewport() {
        observedScrollView = nil
        for observation in scrollerObservations {
            observation.invalidate()
        }
        scrollerObservations.removeAll()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyScrollerlessViewport()
        stopMonitoring()
        guard window != nil else { return }
        // PDFKit's document/scroll subviews receive events before PDFView. Intercept
        // only our commands, leaving text, links and vertical scrolling native.
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [
            .scrollWheel,
            .magnify,
            .smartMagnify,
            .rotate,
            .keyDown,
            .flagsChanged,
            .mouseMoved,
            .leftMouseDown,
            .pressure,
        ]) { [weak self] event in
            guard let self else { return event }
            return handleEvent(event)
        }
    }

    func handleEvent(_ event: NSEvent) -> NSEvent? {
        guard isInteractive, event.window === window, !isHiddenOrHasHiddenAncestor else { return event }
        switch event.type {
        case .keyDown:
            return handleMonitoredKeyDown(event)
        case .flagsChanged:
            handleMonitoredFlagsChanged(event)
            return event
        case .mouseMoved:
            handleMonitoredMouseMoved(event, at: convert(event.locationInWindow, from: nil))
            return event
        default:
            return handlePointedEvent(event)
        }
    }

    private func handlePointedEvent(_ event: NSEvent) -> NSEvent? {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return event }
        switch event.type {
        case .leftMouseDown:
            handleMonitoredLeftMouseDown(at: point)
            return event
        case .pressure:
            return handleMonitoredPressure(event, at: point) ? nil : event
        case .magnify:
            owner?.zoom(by: 1 + event.magnification, at: point)
            return nil
        case .smartMagnify:
            owner?.toggleActualSize(at: point)
            return nil
        case .rotate:
            handleRotation(phase: event.phase, rotation: CGFloat(event.rotation))
            return nil
        case .scrollWheel:
            return handleMonitoredScrollWheel(event, at: point)
        default:
            return event
        }
    }

    private func handleMonitoredKeyDown(_ event: NSEvent) -> NSEvent? {
        guard let responder = window?.firstResponder as? NSView,
              responder === self || responder.isDescendant(of: self),
              (responder as? NSTextView)?.isEditable != true
        else { return event }
        return handleKey(event) ? nil : event
    }

    private func handleMonitoredScrollWheel(_ event: NSEvent, at point: CGPoint) -> NSEvent? {
        if commandScrollZoom.consume(event, zoom: { owner?.zoom(by: $0, at: point) }) {
            stopSmoothScroll()
            scrollRouter.reset()
            return nil
        }
        if let factor = MouseWheelZoomPolicy.factor(
            for: event,
            allowsUnmodifiedDiscreteWheel: false
        ) {
            stopSmoothScroll()
            scrollRouter.reset()
            owner?.zoom(by: factor, at: point)
            return nil
        }
        if consumeSmoothWheel(event, atWindowPoint: event.locationInWindow) {
            return nil
        }
        if event.hasPreciseScrollingDeltas || !event.phase.isEmpty || !event.momentumPhase.isEmpty {
            stopSmoothScroll()
        }
        return routeScroll(event) ? event : nil
    }

    func stopMonitoring() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        stopSmoothScroll()
        scrollRouter.reset()
        rotationGesture.reset()
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        let revision = loadingRevision
        guard revision > 0 else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, loadingRevision == revision else { return }
            onDisplayCycle?(revision)
        }
    }

    /// True hands the event to PDFKit; false consumes a navigation or orphan tail.
    func routeScroll(_ event: NSEvent) -> Bool {
        if abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
            let route = scrollRouter.route(
                event,
                viewportCanConsume: { _ in true },
                navigationIsAvailable: { _ in false }
            )
            // Vertical reading starts with the first packet, before the swipe
            // threshold. A navigation stream or an orphaned inertial tail must
            // still be consumed, including when its dominant axis changes.
            return route == .viewport || (
                !scrollRouter.ownsNavigation && event.momentumPhase.isEmpty
                    && !event.phase.contains(.cancelled)
            )
        }
        let route = scrollRouter.route(event, viewportCanConsume: { [weak self] intent in
            guard let scroll = self?.nativeScrollView else { return false }
            if intent.axis == .vertical { return true }
            var proposed = scroll.contentView.bounds
            let origin = proposed.origin
            proposed.origin.x -= intent.deviceDelta * max(scroll.documentView?.frame.width ?? 1, 1)
            let constrained = scroll.contentView.constrainBoundsRect(proposed)
            return abs(constrained.origin.x - origin.x) > 1 / (self?.window?.backingScaleFactor ?? 1)
        }, navigationIsAvailable: { [weak self] swipe in
            guard let self, horizontalNavigationEnabled, case let .horizontal(direction) = swipe else { return false }
            return canNavigateHorizontally(direction)
        })
        switch route {
        case .viewport: return true
        case let .navigate(.horizontal(direction)):
            navigateHorizontally(direction)
            return false
        case .navigate, .suppress: return false
        }
    }

    override func magnify(with event: NSEvent) {
        owner?.zoom(by: 1 + event.magnification, at: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        owner?.toggleActualSize(at: convert(event.locationInWindow, from: nil))
    }

    override func rotate(with event: NSEvent) {
        handleRotation(phase: event.phase, rotation: CGFloat(event.rotation))
    }

    func handleRotation(phase: NSEvent.Phase, rotation: CGFloat) {
        guard let direction = rotationGesture.consume(phase: phase, rotation: rotation) else {
            return
        }
        switch direction {
        case .counterClockwise:
            owner?.rotateLeft()
        case .clockwise:
            owner?.rotateRight()
        }
    }

    override func zoomIn(_: Any?) {
        owner?.zoom(by: 1.25)
    }

    override func zoomOut(_: Any?) {
        owner?.zoom(by: 0.8)
    }

    override func goBack(_: Any?) {
        owner?.goBack()
    }

    override func goForward(_: Any?) {
        owner?.goForward()
    }

    override func goToNextPage(_: Any?) {
        owner?.selectPage(at: (owner?.pageIndex ?? 0) + 1)
    }

    override func goToPreviousPage(_: Any?) {
        owner?.selectPage(at: (owner?.pageIndex ?? 0) - 1)
    }

    override func goToFirstPage(_: Any?) {
        owner?.selectPage(at: 0)
    }

    override func goToLastPage(_: Any?) {
        owner?.selectPage(at: (owner?.pageCount ?? 1) - 1)
    }

    override func performTextFinderAction(_: Any?) {
        owner?.openSearch()
    }

    override func menu(for _: NSEvent) -> NSMenu? {
        buildContextMenu()
    }

    override func setCursorFor(_ area: PDFAreaOfInterest) {
        let windowPoint = window?.convertPoint(fromScreen: NSEvent.mouseLocation) ?? .zero
        setCursorFor(area, atWindowPoint: windowPoint)
    }

    override func copy(_ sender: Any?) {
        guard document?.allowsCopying == true else { return }
        super.copy(sender)
        guard let selection = currentSelection,
              let cleaned = PDFScientificTextExtractor.extractText(from: selection, in: document),
              !cleaned.isEmpty
        else { return }
        let pasteboard = NSPasteboard.general
        if selection.selectionsByLine().count > 1, cleaned != selection.string {
            pasteboard.clearContents()
        }
        pasteboard.setString(cleaned, forType: .string)
    }
}
