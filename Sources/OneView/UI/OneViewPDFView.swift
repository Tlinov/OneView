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
    private var scrollRouter = MediaScrollGestureRouter()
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
            .keyDown,
        ]) { [weak self] event in
            guard let self else { return event }
            return handleEvent(event)
        }
    }

    func handleEvent(_ event: NSEvent) -> NSEvent? {
        guard isInteractive, event.window === window, !isHiddenOrHasHiddenAncestor else { return event }
        if event.type == .keyDown {
            guard let responder = window?.firstResponder as? NSView,
                  responder === self || responder.isDescendant(of: self),
                  (responder as? NSTextView)?.isEditable != true
            else { return event }
            return handleKey(event) ? nil : event
        }
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return event }
        if event.type == .scrollWheel, commandScrollZoom.consume(event, zoom: { owner?.zoom(by: $0, at: point) }) {
            scrollRouter.reset()
            return nil
        }
        if event.type == .magnify {
            owner?.zoom(by: 1 + event.magnification, at: point)
            return nil
        }
        return routeScroll(event) ? event : nil
    }

    func stopMonitoring() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        scrollRouter.reset()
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

    override func zoomIn(_: Any?) {
        owner?.zoom(by: 1.25)
    }

    override func zoomOut(_: Any?) {
        owner?.zoom(by: 0.8)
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

    @objc private func fitPageCommand(_: Any?) {
        owner?.fitPage()
    }

    @objc private func fitWidthCommand(_: Any?) {
        owner?.fitWidth()
    }

    @objc private func actualSizeCommand(_: Any?) {
        owner?.setScale(1)
    }

    @objc private func printDocument(_: Any?) {
        owner?.printDocument()
    }

    override func menu(for _: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        struct Command {
            let title: String
            let action: Selector
            let enabled: Bool
            init(_ title: String, _ action: Selector, _ enabled: Bool) {
                self.title = title
                self.action = action
                self.enabled = enabled
            }
        }
        let commands: [Command] = [
            Command(OneViewL10n.string("menu.edit.copy"), #selector(copy(_:)), owner?.canCopy == true),
            Command(OneViewL10n.string("menu.edit.find"), #selector(performTextFinderAction(_:)), true),
            Command(OneViewL10n.string("pdf.fit_page"), #selector(fitPageCommand(_:)), true),
            Command(OneViewL10n.string("pdf.fit_width"), #selector(fitWidthCommand(_:)), true),
            Command("100%", #selector(actualSizeCommand(_:)), true),
            Command(OneViewL10n.string("menu.view.zoom_in"), #selector(zoomIn(_:)), true),
            Command(OneViewL10n.string("menu.view.zoom_out"), #selector(zoomOut(_:)), true),
            Command(OneViewL10n.string("pdf.previous_page"), #selector(goToPreviousPage(_:)), canGoToPreviousPage),
            Command(OneViewL10n.string("pdf.next_page"), #selector(goToNextPage(_:)), canGoToNextPage),
            Command(OneViewL10n.string("pdf.back"), #selector(goBack(_:)), canGoBack),
            Command(OneViewL10n.string("pdf.forward"), #selector(goForward(_:)), canGoForward),
            Command(OneViewL10n.string("pdf.print"), #selector(printDocument(_:)), document?.allowsPrinting == true),
        ]
        menu.autoenablesItems = false
        for command in commands {
            let item = NSMenuItem(title: command.title, action: command.action, keyEquivalent: "")
            item.target = self
            item.isEnabled = command.enabled
            menu.addItem(item)
        }
        return menu
    }

    override func copy(_ sender: Any?) {
        guard document?.allowsCopying == true else { return }
        super.copy(sender)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .control, .option]) == .command {
            return handleCommandKey(event)
        }
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        switch event.keyCode {
        case 123: navigateIfAvailable(.previous)
        case 124: navigateIfAvailable(.next)
        case 126: goToPreviousPage(nil)
        case 125: goToNextPage(nil)
        case 116: owner?.scrollViewport(forward: false)
        case 121: owner?.scrollViewport(forward: true)
        default: return false
        }
        return true
    }

    private func navigateIfAvailable(_ direction: NavigationDirection) {
        if canNavigateHorizontally(direction) { navigateHorizontally(direction) }
    }

    private func handleCommandKey(_ event: NSEvent) -> Bool {
        switch event.charactersIgnoringModifiers {
        case "0": owner?.fitPage()
        case "1": owner?.setScale(1)
        case "2": owner?.fitWidth()
        case "f": owner?.openSearch()
        case "g": owner?.nextSearchResult(forward: !event.modifierFlags.contains(.shift))
        case "[": owner?.goBack()
        case "]": owner?.goForward()
        case "p": owner?.printDocument()
        default: return false
        }
        return true
    }
}
