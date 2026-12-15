import AppKit
import Combine
import WebKit

package final class TextDocumentWebView: WKWebView, ObservableObject {
    private struct PendingArbitration {
        let id: UInt64
        let representationGeneration: UInt64
        let documentURL: URL?
        let trigger: NSEvent
        let direction: NavigationDirection
        var tail: [NSEvent] = []
    }

    weak var textFinder: TextDocumentFinder?
    var windowScaler: TextDocumentWindowScaler = .inert
    @Published package private(set) var isEditingDocument = false
    private var representedDocumentID = ""
    private var representedDocumentURL: URL?
    private var navigateHorizontally: (NavigationDirection) -> Void = { _ in }
    private var canNavigateHorizontally: (NavigationDirection) -> Bool = { _ in true }
    private var horizontalNavigationEnabled = true
    private let commandScrollZoom = CommandScrollZoom()
    private var mediaNavigationGesture = MediaNavigationGesture()
    var gutterStepper = GutterLineScrollStepper()
    var lineNumbersBounds: CGRect?
    var isSmoothWheelScrolling = false
    private var representationGeneration: UInt64 = 0
    private var arbitrationSequence: UInt64 = 0
    private var pendingArbitration: PendingArbitration?
    private var suppressesNavigatedGestureTail = false
    private(set) var viewportController = TextDocumentViewportController()
    private var documentViewportFailureHandler: (@MainActor (Error) -> Void)?

    override package var isOpaque: Bool {
        false
    }

    package var revealsHostWindowMaterial: Bool {
        underPageBackgroundColor.alphaComponent == 0
            && layer?.backgroundColor?.alpha == 0
            && (value(forKey: "drawsBackground") as? Bool) == false
    }

    func revealHostWindowMaterial() {
        underPageBackgroundColor = .clear
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        // WKWebView otherwise keeps an opaque compositor backing even when the page is clear.
        setValue(false, forKey: "drawsBackground")
    }

    func seedZoomCommand(_ commandID: UUID?) {
        viewportController.seedCommandID(commandID)
    }

    func invalidateDocumentViewport() {
        viewportController.invalidate()
        windowScaler = .inert
        documentViewportFailureHandler = nil
        lineNumbersBounds = nil
        gutterStepper.reset()
        cancelSmoothWheelScroll()
    }

    func onDocumentViewportFailure(_ handler: @escaping @MainActor (Error) -> Void) {
        documentViewportFailureHandler = handler
    }

    func reportDocumentViewportFailure(_ error: Error) {
        documentViewportFailureHandler?(error)
    }

    override package func setFrameSize(_ newSize: NSSize) {
        let previousSize = frame.size
        super.setFrameSize(newSize)
        guard abs(previousSize.width - frame.width) > 0.000_001
            || abs(previousSize.height - frame.height) > 0.000_001
        else { return }
        viewportController.rebaseDocumentLayoutAfterExternalResize(in: self)
    }

    func updateRepresentation(
        documentID: String,
        documentURL: URL,
        horizontalNavigationEnabled: Bool,
        canNavigateHorizontally: @escaping (NavigationDirection) -> Bool,
        navigateHorizontally: @escaping (NavigationDirection) -> Void
    ) {
        self.navigateHorizontally = navigateHorizontally
        self.canNavigateHorizontally = canNavigateHorizontally
        self.horizontalNavigationEnabled = horizontalNavigationEnabled
        let normalizedURL = documentURL.standardizedFileURL
        guard representedDocumentID != documentID
            || representedDocumentURL != normalizedURL
        else { return }
        if isEditingDocument { isEditingDocument = false }
        representedDocumentID = documentID
        representedDocumentURL = normalizedURL
        representationGeneration &+= 1
        pendingArbitration = nil
    }

    func represents(documentID: String) -> Bool {
        !documentID.isEmpty && representedDocumentID == documentID
    }

    func updateDocumentFocus(_ focused: Bool, documentID: String) {
        guard represents(documentID: documentID), isEditingDocument != focused else { return }
        isEditingDocument = focused
    }

    override package func performTextFinderAction(_: Any?) {
        textFinder?.open()
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        commandScrollZoom.observe(self)
    }

    override package func magnify(with event: NSEvent) {
        viewportController.magnify(with: event, in: self, windowScaler: windowScaler)
    }

    func consume(_ command: ViewerControls.Event?) {
        viewportController.consume(command, in: self, windowScaler: windowScaler)
    }

    func prepareDocumentViewport() {
        viewportController.prepareDocumentLayout(in: self)
    }

    var isDocumentViewportSettled: Bool {
        viewportController.isSettled
    }

    func zoomDocument(by factor: CGFloat) {
        viewportController.zoom(
            by: factor,
            in: self,
            windowScaler: windowScaler
        )
    }

    package func selectAllDocumentSource(completion: @escaping @MainActor (Bool) -> Void) {
        performEditorCommand("selectAll", completion: completion)
    }

    package func undoDocumentEdit(completion: @escaping @MainActor (Bool) -> Void) {
        performEditorCommand("undo", completion: completion)
    }

    package func redoDocumentEdit(completion: @escaping @MainActor (Bool) -> Void) {
        performEditorCommand("redo", completion: completion)
    }

    override package func scrollWheel(with event: NSEvent) {
        if consumeCommandScroll(event) {
            cancelSmoothWheelScroll()
            return
        }
        if let factor = MouseWheelZoomPolicy.factor(
            for: event,
            allowsUnmodifiedDiscreteWheel: false
        ) {
            cancelSmoothWheelScroll()
            mediaNavigationGesture.reset()
            gutterStepper.reset()
            zoomDocument(by: factor)
            return
        }
        if consumeGutterLineScroll(event) {
            cancelSmoothWheelScroll()
            mediaNavigationGesture.reset()
            return
        }
        if consumeSmoothDiscreteWheel(event) {
            mediaNavigationGesture.reset()
            return
        }
        cancelSmoothWheelScroll()
        guard horizontalNavigationEnabled else {
            forwardPendingArbitrationToWebContent()
            suppressesNavigatedGestureTail = false
            mediaNavigationGesture.reset()
            super.scrollWheel(with: event)
            return
        }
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
        guard canNavigateHorizontally(direction) else {
            mediaNavigationGesture.reset()
            super.scrollWheel(with: event)
            return
        }
        beginArbitration(event: event, direction: direction)
    }

    private func performEditorCommand(
        _ command: String,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        evaluateJavaScript("window.OneViewDocumentBridge?.\(command)?.() ?? false") { value, _ in
            completion(value as? Bool == true)
        }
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
        evaluateJavaScript(script) { [weak self] value, error in
            self?.finishArbitration(
                id: arbitrationID,
                representationGeneration: generation,
                mayNavigate: error == nil && (value as? Bool) == false
            )
        }
        // A missing answer leaves the gesture with the document. Never
        // change files unless WebKit has confirmed the horizontal boundary.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
            self?.finishArbitration(
                id: arbitrationID,
                representationGeneration: generation,
                mayNavigate: false
            )
        }
    }

    private func finishArbitration(
        id: UInt64,
        representationGeneration: UInt64,
        mayNavigate: Bool
    ) {
        guard let arbitration = pendingArbitration,
              arbitration.id == id,
              arbitration.representationGeneration == representationGeneration,
              self.representationGeneration == representationGeneration,
              representedDocumentURL == arbitration.documentURL
        else { return }
        pendingArbitration = nil
        guard mayNavigate, horizontalNavigationEnabled, canNavigateHorizontally(arbitration.direction) else {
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

    func cssClientPoint(for event: NSEvent) -> CGPoint {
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
}

extension TextDocumentWebView {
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
            if (node.classList?.contains("cm-scroller") && canConsume(node)) return true;
            if (node.classList?.contains("oneview-diagram")) {
              const canvas = node.shadowRoot?.querySelector(".diagram-canvas");
              if (canvas && canConsume(canvas)) return true;
            }
          }
          return false;
        })()
        """
    }
}

extension TextDocumentWebView: CommandScrollZoomTarget {
    func consumeCommandScroll(_ event: NSEvent) -> Bool {
        if commandScrollZoom.consume(event, zoom: { zoomDocument(by: $0) }) {
            pendingArbitration = nil
            suppressesNavigatedGestureTail = false
            mediaNavigationGesture.reset()
            return true
        }
        return false
    }
}
