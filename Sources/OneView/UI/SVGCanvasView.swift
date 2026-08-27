import AppKit
@preconcurrency import WebKit

struct SVGNativeSurfaceGeometry: Equatable {
    let transitionRevision: UInt64?
    let rendererViewport: CGSize
    let visibleFrame: CGRect
}

final class SVGCanvasView: NSView {
    let inputSurface = CanvasImageView()
    weak var viewportTransaction: SVGViewportTransaction?

    private let webView: WKWebView
    private(set) var presentsInteractiveDocument = false
    private(set) var windowSurfaceTransition: ImageCanvasWindowSurfaceTransition?
    private var lastWindowSurfaceRevision: UInt64 = 0
    private var rendererIsTransformed = false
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
        layoutRendererSurface()
        inputSurface.frame = bounds
        viewportTransaction?.synchronizeTransitionViewFrame()
    }

    private func layoutRendererSurface() {
        guard let transition = windowSurfaceTransition else {
            if rendererIsTransformed {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                webView.layer?.setAffineTransform(.identity)
                CATransaction.commit()
                rendererIsTransformed = false
            }
            webView.autoresizingMask = [.width, .height]
            webView.frame = bounds
            return
        }

        let targetSize = transition.targetViewport
        guard targetSize.width > 0, targetSize.height > 0,
              bounds.width > 0, bounds.height > 0,
              let rendererLayer = webView.layer
        else { return }

        let scale = CGSize(
            width: bounds.width / targetSize.width,
            height: bounds.height / targetSize.height
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        webView.autoresizingMask = []
        if !rendererIsTransformed || webView.bounds.size != targetSize {
            rendererLayer.setAffineTransform(.identity)
            webView.frame = CGRect(origin: bounds.origin, size: targetSize)
        }
        rendererLayer.setAffineTransform(
            CGAffineTransform(
                scaleX: scale.width,
                y: scale.height
            )
        )
        rendererLayer.position = CGPoint(
            x: bounds.minX + rendererLayer.anchorPoint.x * bounds.width,
            y: bounds.minY + rendererLayer.anchorPoint.y * bounds.height
        )
        CATransaction.commit()
        rendererIsTransformed = true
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

    var renderingView: WKWebView {
        webView
    }

    var nativeSurfaceGeometry: SVGNativeSurfaceGeometry {
        let rendererViewport = webView.bounds.size
        return SVGNativeSurfaceGeometry(
            transitionRevision: windowSurfaceTransition?.revision,
            rendererViewport: rendererViewport,
            visibleFrame: rendererVisibleFrame(viewport: rendererViewport)
        )
    }

    private func rendererVisibleFrame(viewport: CGSize) -> CGRect {
        guard let rendererLayer = webView.layer else { return webView.frame }
        let transform = rendererLayer.affineTransform()
        guard !transform.isIdentity else { return webView.frame }
        let visibleSize = CGSize(
            width: viewport.width * abs(transform.a),
            height: viewport.height * abs(transform.d)
        )
        return CGRect(
            x: rendererLayer.position.x - rendererLayer.anchorPoint.x * visibleSize.width,
            y: rendererLayer.position.y - rendererLayer.anchorPoint.y * visibleSize.height,
            width: visibleSize.width,
            height: visibleSize.height
        )
    }

    func setDocumentInteraction(_ isInteractive: Bool) {
        guard presentsInteractiveDocument != isInteractive else { return }
        presentsInteractiveDocument = isInteractive
        updateInputSurfaceVisibility()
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
        windowSurfaceTransition = nil
        updateInputSurfaceVisibility()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func updateInputSurfaceVisibility() {
        inputSurface.isHidden = presentsInteractiveDocument && windowSurfaceTransition == nil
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
    func imageCanvasWindowSurfaceTransitionDidChange(
        _ change: ImageCanvasWindowSurfaceTransitionChange
    ) {
        switch change {
        case let .active(transition):
            guard transition.targetViewport.width > 0,
                  transition.targetViewport.height > 0,
                  transition.revision > lastWindowSurfaceRevision
            else { return }
            lastWindowSurfaceRevision = transition.revision
            windowSurfaceTransition = transition
        case let .retired(revision):
            guard windowSurfaceTransition?.revision == revision else { return }
            windowSurfaceTransition = nil
        }
        updateInputSurfaceVisibility()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }
}

extension SVGCanvasView: ImageCanvasDocumentScaling {
    func imageCanvasSetMagnification(_ magnification: CGFloat, centeredAt point: CGPoint) {
        guard magnification.isFinite, magnification > 0 else { return }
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
