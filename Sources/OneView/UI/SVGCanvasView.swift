import AppKit
@preconcurrency import WebKit

final class SVGCanvasView: NSView {
    let inputSurface = CanvasImageView()
    var windowTargetChanged: (Bool) -> Void = { _ in }
    weak var viewportTransaction: SVGViewportTransaction?

    private let webView: WKWebView
    let staticDrawing = SVGStaticDrawingSurface()
    private var fittedDrawingScale: CGFloat?
    private(set) var intendedMagnification: CGFloat = 1
    private(set) var requiresAuthoredVector = false
    private(set) var viewportRevision: UInt64 = 0

    var showsOpeningImage: Bool {
        staticDrawing.isOpening
    }

    private(set) var presentsInteractiveDocument = false
    private var interactionMonitor: Any?

    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true
        webView.frame = bounds
        webView.autoresizingMask = []
        addSubview(webView)
        inputSurface.setAccessibilityRole(.image)
        inputSurface.frame = bounds
        inputSurface.autoresizingMask = [.width, .height]
        addSubview(inputSurface)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool {
        true
    }

    override func setFrameSize(_ newSize: NSSize) {
        if frame.size != newSize { viewportRevision &+= 1 }
        super.setFrameSize(newSize)
        synchronizeDrawingGeometry()
    }

    override func setBoundsSize(_ newSize: NSSize) {
        if bounds.size != newSize { viewportRevision &+= 1 }
        super.setBoundsSize(newSize)
        synchronizeDrawingGeometry()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        viewportRevision &+= 1
        staticDrawing.update(in: self)
    }

    override func layout() {
        super.layout()
        synchronizeDrawingGeometry()
    }

    private func synchronizeDrawingGeometry() {
        if !staticDrawing.presentsZoom, webView.frame != bounds { webView.frame = bounds }
        if inputSurface.frame != bounds { inputSurface.frame = bounds }
        viewportTransaction?.synchronizeTransitionViewFrame()
        staticDrawing.update(in: self)
    }

    var hasMagnificationTransitionBuffer: Bool {
        viewportTransaction?.hasTransitionBuffer == true
            || viewportTransaction?.hasRecoveryCover == true
    }

    var hasMagnificationRecoveryCover: Bool {
        viewportTransaction?.hasRecoveryCover == true
    }

    var lastZoomRefinementUsedBuffer: Bool {
        viewportTransaction?.lastRefinementUsedBuffer == true
    }

    func trackFittedDrawingScale() {
        if fittedDrawingScale == nil { fittedDrawingScale = webView.magnification }
    }

    private func requestDrawingScale(_ magnification: CGFloat) {
        guard intendedMagnification != magnification else { return }
        intendedMagnification = magnification
        viewportRevision &+= 1
        guard let fittedDrawingScale else { return }
        if !requiresAuthoredVector {
            guard abs(magnification - fittedDrawingScale) > max(0.000_001, fittedDrawingScale * 0.000_001)
            else { return }
            requiresAuthoredVector = true
            if !staticDrawing.hasPreview {
                webView.evaluateJavaScript(SVGOpeningImage.restoreAuthoredDrawing, completionHandler: nil)
            }
        }
        staticDrawing.beginZoom(in: self)
    }

    func showOpeningImage(_ image: CGImage) {
        staticDrawing.showOpening(image, in: self)
    }

    func revealCurrentOpeningFrame(confirm: (UInt64) async throws -> Void) async throws {
        while true {
            try Task.checkCancellation()
            let revision = viewportRevision
            do {
                try await confirm(revision)
            } catch {
                if revision == viewportRevision { throw error }
                continue
            }
            try Task.checkCancellation()
            if revision == viewportRevision {
                staticDrawing.documentDidLoad(in: self)
                return
            }
        }
    }

    var renderingView: WKWebView {
        webView
    }

    func setDocumentInteraction(_ isInteractive: Bool) {
        guard presentsInteractiveDocument != isInteractive else { return }
        presentsInteractiveDocument = isInteractive
        inputSurface.isHidden = isInteractive
        if isInteractive {
            installInteractionMonitor()
        } else {
            removeInteractionMonitor()
        }
        if !isInteractive, webView.window?.firstResponder === webView {
            webView.window?.makeFirstResponder(inputSurface)
        }
    }

    func invalidateInteractionRouting() {
        presentsInteractiveDocument = false
        removeInteractionMonitor()
    }

    private func installInteractionMonitor() {
        guard interactionMonitor == nil else { return }
        interactionMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.scrollWheel, .magnify, .keyDown]
        ) { [weak self] event in
            guard let self, let eventWindow = event.window else { return event }
            return routeInteractiveDocumentEvent(event, in: eventWindow)
        }
    }

    private func removeInteractionMonitor() {
        guard let interactionMonitor else { return }
        NSEvent.removeMonitor(interactionMonitor)
        self.interactionMonitor = nil
    }

    func routeInteractiveDocumentEvent(
        _ event: NSEvent,
        in eventWindow: NSWindow,
        locationInWindow: CGPoint? = nil
    ) -> NSEvent? {
        guard presentsInteractiveDocument,
              let window,
              eventWindow === window
        else { return event }
        switch event.type {
        case .scrollWheel, .magnify:
            guard eventTargetsWebDocument(
                in: window,
                locationInWindow: locationInWindow ?? event.locationInWindow
            ),
                let outerScrollView = enclosingImageCanvasScrollView
            else { return event }
            if event.type == .scrollWheel {
                outerScrollView.scrollWheel(with: event)
            } else {
                outerScrollView.magnify(with: event)
            }
            return nil
        case .keyDown:
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard modifiers == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "c",
                  firstResponderBelongsToWebDocument(in: window)
            else { return event }
            inputSurface.copyContent(to: .general)
            return nil
        default:
            return event
        }
    }

    private func eventTargetsWebDocument(
        in window: NSWindow,
        locationInWindow: CGPoint
    ) -> Bool {
        guard let target = window.contentViewHit(at: locationInWindow) else { return false }
        return target === webView || target.isDescendant(of: webView)
    }

    private func firstResponderBelongsToWebDocument(in window: NSWindow) -> Bool {
        guard let responder = window.firstResponder as? NSView else { return false }
        return responder === webView || responder.isDescendant(of: webView)
    }
}

extension SVGCanvasView: ImageCanvasWindowTargetResponding {
    func imageCanvasWindowTargetDidChange(isActive: Bool) {
        windowTargetChanged(isActive)
    }
}

extension SVGCanvasView: ImageCanvasDocumentScaling {
    func imageCanvasSetMagnification(_ magnification: CGFloat, centeredAt point: CGPoint) {
        guard magnification.isFinite, magnification > 0 else { return }
        requestDrawingScale(magnification)
        if let viewportTransaction {
            viewportTransaction.setImmediately(magnification, centeredAt: point)
        } else if !staticDrawing.presentsZoom {
            webView.setMagnification(magnification, centeredAt: point)
        }
        staticDrawing.update(in: self)
    }

    var renderingMagnification: CGFloat {
        webView.magnification
    }
}

extension SVGCanvasView: ImageCanvasDeferredDocumentScaling {
    var imageCanvasLayoutMagnification: CGFloat {
        viewportTransaction?.layoutMagnification ?? webView.magnification
    }

    var imageCanvasNeedsMagnificationRefinement: Bool {
        viewportTransaction?.needsRefinement == true
    }

    func imageCanvasRefineMagnification(
        _ magnification: CGFloat,
        applyGeometry: @escaping @MainActor (CGFloat) -> CGPoint?,
        completion: @escaping @MainActor (SVGViewportTransaction.Outcome) -> Void
    ) {
        requestDrawingScale(magnification)
        if staticDrawing.presentsZoom, let point = applyGeometry(magnification) {
            imageCanvasSetMagnification(magnification, centeredAt: point)
            completion(.committed(magnification: magnification))
            return
        }
        guard let viewportTransaction else {
            if let point = applyGeometry(magnification) {
                webView.setMagnification(magnification, centeredAt: point)
                completion(.committed(magnification: magnification))
            } else {
                completion(.failed(magnification: webView.magnification))
            }
            return
        }
        viewportTransaction.refine(
            to: magnification,
            applyGeometry: applyGeometry,
            completion: completion
        )
    }
}
