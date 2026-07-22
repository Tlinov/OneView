import AppKit
import WebKit

final class NavigationAwareMarkdownWebView: WKWebView {
    private struct PendingArbitration {
        let id: UInt64
        let representationGeneration: UInt64
        let documentURL: URL?
        let trigger: NSEvent
        let direction: NavigationDirection
        var tail: [NSEvent] = []
    }

    let textFinder = MarkdownTextFinder()
    var resizeWindow: ViewerWindowZoomHandler = { _ in nil }
    private var didClaimInitialFocus = false
    private var representedDocumentURL: URL?
    private var navigateHorizontally: (NavigationDirection) -> Void = { _ in }
    private var mediaNavigationGesture = MediaNavigationGesture()
    private var representationGeneration: UInt64 = 0
    private var arbitrationSequence: UInt64 = 0
    private var pendingArbitration: PendingArbitration?
    private var suppressesNavigatedGestureTail = false
    private var viewportPanOwnsGesture = false
    private let zoomController = TextDocumentZoomController()

    func updateRepresentation(
        documentURL: URL,
        navigateHorizontally: @escaping (NavigationDirection) -> Void
    ) {
        self.navigateHorizontally = navigateHorizontally
        let normalizedURL = documentURL.standardizedFileURL
        guard representedDocumentURL != normalizedURL else { return }
        representedDocumentURL = normalizedURL
        zoomController.reset()
        representationGeneration &+= 1
        pendingArbitration = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !didClaimInitialFocus else { return }
        didClaimInitialFocus = true
        window.makeFirstResponder(self)
    }

    override func performTextFinderAction(_: Any?) {
        textFinder.toggle(in: self)
    }

    override func magnify(with event: NSEvent) {
        let screenAnchor = event.window?.convertPoint(toScreen: event.locationInWindow)
        guard let step = zoomController.magnificationStep(
            for: event,
            screenAnchor: screenAnchor
        ) else { return }
        zoomDocument(by: step.factor, screenAnchor: step.screenAnchor)
    }

    func consume(_ command: ViewerControls.Event?) {
        guard let factor = zoomController.factor(for: command) else { return }
        zoomDocument(by: factor)
    }

    func zoomDocument(by factor: CGFloat, screenAnchor: CGPoint? = nil) {
        guard let target = zoomController.target(
            factor: factor,
            currentMagnification: magnification,
            resizeWindow: resizeWindow
        ) else { return }
        window?.contentView?.layoutSubtreeIfNeeded()
        let viewportCenter = CGPoint(x: bounds.midX, y: bounds.midY)
        let center = if let windowScreenAnchor = target.windowScreenAnchor {
            pointInViewport(windowScreenAnchor) ?? viewportCenter
        } else {
            screenAnchor.flatMap(pointInViewport) ?? viewportCenter
        }
        setMagnification(target.magnification, centeredAt: center)
    }

    private func pointInViewport(_ screenPoint: CGPoint) -> CGPoint? {
        guard let window else { return nil }
        return convert(window.convertPoint(fromScreen: screenPoint), from: nil)
    }

    func selectAllDocumentSource(completion: @escaping @MainActor (Bool) -> Void) {
        evaluateJavaScript("window.ImagenDocumentBridge?.selectAll?.() ?? false") { value, _ in
            completion(value as? Bool == true)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard !routeViewportPan(event) else { return }
        if suppressesNavigatedGestureTail, suppressTailEventOrBeginNextGesture(event) {
            return
        }
        if pendingArbitration != nil {
            pendingArbitration?.tail.append(event)
            return
        }
        let swipe = mediaNavigationGesture.consume(event)
        guard case let .horizontal(direction) = swipe else {
            super.scrollWheel(with: event)
            return
        }
        beginArbitration(event: event, direction: direction)
    }

    private func routeViewportPan(_ event: NSEvent) -> Bool {
        if viewportPanOwnsGesture {
            forwardScrollToWebContent(event)
            if gestureDidEnd(event) {
                viewportPanOwnsGesture = false
                mediaNavigationGesture.reset()
            }
            return true
        }
        if magnification > 1.001 {
            forwardPendingArbitrationToWebContent()
            suppressesNavigatedGestureTail = false
            mediaNavigationGesture.reset()
            viewportPanOwnsGesture = !event.phase.isEmpty && !gestureDidEnd(event)
            forwardScrollToWebContent(event)
            return true
        }
        return false
    }

    private func beginArbitration(event: NSEvent, direction: NavigationDirection) {
        let clientPoint = cssClientPoint(for: event)
        let script = Self.horizontalScrollQuery(
            clientX: clientPoint.x,
            clientY: clientPoint.y,
            direction: direction
        )
        arbitrationSequence &+= 1
        let arbitrationID = arbitrationSequence
        let generation = representationGeneration
        pendingArbitration = PendingArbitration(
            id: arbitrationID,
            representationGeneration: generation,
            documentURL: representedDocumentURL,
            trigger: event,
            direction: direction
        )
        evaluateJavaScript(script) { [weak self] value, _ in
            self?.finishArbitration(
                id: arbitrationID,
                representationGeneration: generation,
                embeddedScrollerCanConsume: value as? Bool == true
            )
        }
        // Погибший или надолго занятый WebContent не должен замораживать жесты:
        // не решённый за 250 мс арбитраж распускается в пользу контента —
        // навигация не срабатывает по догадке, а буфер жеста освобождается.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.finishArbitration(
                id: arbitrationID,
                representationGeneration: generation,
                embeddedScrollerCanConsume: true
            )
        }
    }

    private func finishArbitration(
        id: UInt64,
        representationGeneration: UInt64,
        embeddedScrollerCanConsume: Bool
    ) {
        guard let arbitration = pendingArbitration,
              arbitration.id == id,
              arbitration.representationGeneration == representationGeneration,
              self.representationGeneration == representationGeneration,
              representedDocumentURL == arbitration.documentURL
        else { return }
        pendingArbitration = nil
        if embeddedScrollerCanConsume || magnification > 1.001 {
            forwardArbitrationToWebContent(arbitration)
            return
        }

        for event in arbitration.tail {
            _ = mediaNavigationGesture.consume(event)
        }
        suppressesNavigatedGestureTail = !arbitration.trigger.phase.isEmpty
            && !navigationTailDidEnd(arbitration.trigger)
            && !arbitration.tail.contains(where: navigationTailDidEnd)
        navigateHorizontally(arbitration.direction)
    }

    private func suppressTailEventOrBeginNextGesture(_ event: NSEvent) -> Bool {
        let beginsNewGesture = event.phase.contains(.began)
            || (event.phase.isEmpty && event.momentumPhase.isEmpty)
        if beginsNewGesture {
            suppressesNavigatedGestureTail = false
            mediaNavigationGesture.reset()
            return false
        }
        if navigationTailDidEnd(event) {
            suppressesNavigatedGestureTail = false
            mediaNavigationGesture.reset()
        }
        return true
    }

    private func gestureDidEnd(_ event: NSEvent) -> Bool {
        event.phase.contains(.ended) || event.phase.contains(.cancelled)
            || event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled)
    }

    private func navigationTailDidEnd(_ event: NSEvent) -> Bool {
        event.phase.contains(.cancelled)
            || event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled)
    }

    private func forwardScrollToWebContent(_ event: NSEvent) {
        super.scrollWheel(with: event)
    }

    private func forwardPendingArbitrationToWebContent() {
        guard let arbitration = pendingArbitration else { return }
        pendingArbitration = nil
        forwardArbitrationToWebContent(arbitration)
    }

    private func forwardArbitrationToWebContent(_ arbitration: PendingArbitration) {
        forwardScrollToWebContent(arbitration.trigger)
        for event in arbitration.tail {
            _ = mediaNavigationGesture.consume(event)
            forwardScrollToWebContent(event)
        }
    }

    private func cssClientPoint(for event: NSEvent) -> CGPoint {
        let point: CGPoint
        if event.window == nil, let window {
            let windowPoint = window.convertPoint(fromScreen: event.locationInWindow)
            point = convert(windowPoint, from: nil)
        } else {
            point = convert(event.locationInWindow, from: nil)
        }
        let scale = max(magnification, 0.01)
        let top = isFlipped ? point.y : bounds.height - point.y
        return CGPoint(x: point.x / scale, y: top / scale)
    }

    private static func horizontalScrollQuery(
        clientX: CGFloat,
        clientY: CGFloat,
        direction: NavigationDirection
    ) -> String {
        let clientX = String(
            format: "%.3f",
            locale: Locale(identifier: "en_US_POSIX"),
            clientX
        )
        let clientY = String(
            format: "%.3f",
            locale: Locale(identifier: "en_US_POSIX"),
            clientY
        )
        let direction = direction == .next ? "next" : "previous"
        return """
        (() => {
          const direction = "\(direction)";
          const canConsume = (scroller) => {
            const maximum = scroller.scrollWidth - scroller.clientWidth;
            if (maximum <= 1) return false;
            return direction === "next"
              ? scroller.scrollLeft < maximum - 1
              : scroller.scrollLeft > 1;
          };
          for (let node = document.elementFromPoint(\(clientX), \(clientY)); node; node = node.parentElement) {
            if (node.matches?.("pre") && canConsume(node)) return true;
            if (node.classList?.contains("imagen-diagram")) {
              const canvas = node.shadowRoot?.querySelector(".diagram-canvas");
              if (canvas && canConsume(canvas)) return true;
            }
          }
          return false;
        })()
        """
    }
}
