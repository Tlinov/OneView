import AppKit
@preconcurrency import WebKit

final class SVGCanvasView: NSView {
    let inputSurface = CanvasImageView()
    var windowTargetChanged: (Bool) -> Void = { _ in }
    weak var viewportTransaction: SVGViewportTransaction?

    private let webView: WKWebView
    private var openingCover: NSImageView?
    private var fittedDrawingScale: CGFloat?
    private(set) var requiresAuthoredVector = false

    var showsOpeningImage: Bool {
        openingCover != nil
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
        webView.autoresizingMask = [.width, .height]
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

    override func layout() {
        super.layout()
        if webView.frame != bounds { webView.frame = bounds }
        if inputSurface.frame != bounds { inputSurface.frame = bounds }
        viewportTransaction?.synchronizeTransitionViewFrame()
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

    private func restoreDrawingForZoom(_ magnification: CGFloat) {
        guard let fittedDrawingScale, !requiresAuthoredVector,
              abs(magnification - fittedDrawingScale) > max(0.000_001, fittedDrawingScale * 0.000_001)
        else { return }
        requiresAuthoredVector = true
        webView.evaluateJavaScript(SVGOpeningImage.restoreAuthoredDrawing, completionHandler: nil)
    }

    func showOpeningImage(_ image: CGImage) {
        let cover = NSImageView(frame: bounds)
        cover.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        cover.imageScaling = .scaleAxesIndependently
        cover.autoresizingMask = [.width, .height]
        cover.setAccessibilityElement(false)
        webView.alphaValue = 0
        addSubview(cover, positioned: .below, relativeTo: inputSurface)
        openingCover = cover
    }

    func removeOpeningImage() {
        guard let cover = openingCover else { return }
        webView.alphaValue = 1
        cover.removeFromSuperview()
        openingCover = nil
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
            guard let eventWindow = event.window else { return event }
            return self?.routeInteractiveDocumentEvent(event, in: eventWindow) ?? event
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
        guard let contentView = window.contentView else { return false }
        let point = contentView.convert(locationInWindow, from: nil)
        guard let target = contentView.hitTest(point) else { return false }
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
        restoreDrawingForZoom(magnification)
        if let viewportTransaction {
            viewportTransaction.setImmediately(magnification, centeredAt: point)
        } else {
            webView.setMagnification(magnification, centeredAt: point)
        }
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
        restoreDrawingForZoom(magnification)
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
