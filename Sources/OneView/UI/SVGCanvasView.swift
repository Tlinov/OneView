import AppKit
@preconcurrency import WebKit

struct SVGNativeSurfaceGeometry: Equatable {
    let rendererViewport: CGSize
    let visibleFrame: CGRect
}

/// One WebKit vector surface. `ImageCanvasScrollView` owns one magnification and
/// applies it synchronously to both this canvas and WebKit's page scale. The
/// paired output keeps the SVG's logical viewport stable without a compositor
/// layer transform or a second camera timeline.
final class SVGCanvasView: NSView {
    typealias WindowFrameConfirmation = @MainActor (
        ImageCanvasWindowFrameRequest
    ) async throws -> Void

    let inputSurface = CanvasImageView()
    private let webView: WKWebView
    private var openingCover: NSImageView?
    private var fittedDrawingScale: CGFloat?
    private(set) var requiresAuthoredVector = false
    private(set) var viewportRevision: UInt64 = 0

    var showsOpeningImage: Bool {
        openingCover != nil
    }

    var confirmWindowFrame: WindowFrameConfirmation?
    private(set) var intendedMagnification: CGFloat = 1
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
        webView.setAccessibilityHidden(true)
        addSubview(webView)
        inputSurface.setAccessibilityRole(.image)
        inputSurface.frame = bounds
        inputSurface.autoresizingMask = []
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
        synchronizeNativeSurfaceGeometry()
    }

    override func setBoundsSize(_ newSize: NSSize) {
        if bounds.size != newSize { viewportRevision &+= 1 }
        super.setBoundsSize(newSize)
        synchronizeNativeSurfaceGeometry()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        viewportRevision &+= 1
    }

    override func layout() {
        super.layout()
        synchronizeNativeSurfaceGeometry()
    }

    /// Canvas geometry and the remote renderer viewport are one synchronous
    /// value. Relying on a later AppKit autoresizing pass leaves WKWebView one
    /// gesture packet behind and exposes the previous surface at the edges.
    private func synchronizeNativeSurfaceGeometry() {
        // WebKit sends integer-point view sizes to its remote process. Rounding
        // down a fractional canvas cuts off rendered pixels on Retina displays.
        // The canvas is the exact visible clip; only the native drawable extent
        // is rounded up. The fixed logical SVG size and page scale stay intact.
        let drawable = CGRect(
            origin: bounds.origin,
            size: CGSize(width: ceil(bounds.width), height: ceil(bounds.height))
        )
        if webView.frame != drawable {
            webView.frame = drawable
            webView.layoutSubtreeIfNeeded()
        }
        if inputSurface.frame != bounds { inputSurface.frame = bounds }
    }

    func trackFittedDrawingScale() {
        if fittedDrawingScale == nil { fittedDrawingScale = intendedMagnification }
    }

    private func requestDrawingScale(_ magnification: CGFloat) {
        if intendedMagnification != magnification {
            intendedMagnification = magnification
            viewportRevision &+= 1
        }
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

    /// Keep the cover visible until WebKit has painted the viewport that is still on screen.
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
                removeOpeningImage()
                return
            }
        }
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

    var renderingScale: CGFloat {
        webView.magnification
    }

    var nativeSurfaceGeometry: SVGNativeSurfaceGeometry {
        SVGNativeSurfaceGeometry(
            rendererViewport: webView.bounds.size,
            visibleFrame: webView.frame.intersection(bounds)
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
        updateInputSurfaceVisibility()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func updateInputSurfaceVisibility() {
        let authoredDocumentOwnsInput = presentsInteractiveDocument
        inputSurface.isHidden = authoredDocumentOwnsInput
        // A passive SVG can contain hundreds of thousands of drawing nodes.
        // Its native media surface is the accessibility owner; exposing the
        // hidden WebKit subtree would make assistive traversal scale with DOM
        // complexity even though none of those nodes accepts input.
        webView.setAccessibilityHidden(!authoredDocumentOwnsInput)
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

extension SVGCanvasView: ImageCanvasDocumentScaling {
    func imageCanvasSetMagnification(
        _ magnification: CGFloat,
        centeredAt _: CGPoint
    ) {
        guard magnification.isFinite, magnification > 0 else { return }
        requestDrawingScale(magnification)
        let tolerance = max(0.000_001, magnification * 0.000_001)
        guard abs(webView.magnification - magnification) > tolerance else { return }
        // The outer scroll view is the sole camera owner. WebKit receives the
        // same scale around its origin so its CSS viewport stays stable while
        // the vector page is rerasterized directly at the requested scale.
        webView.setMagnification(magnification, centeredAt: .zero)
    }

    func reapplyIntendedMagnification() {
        let magnification = intendedMagnification
        webView.setMagnification(magnification, centeredAt: .zero)
    }
}

extension SVGCanvasView: ImageCanvasDeferredWindowZoomParticipant {
    func imageCanvasConfirmWindowFrame(
        _ request: ImageCanvasWindowFrameRequest
    ) async throws {
        guard let confirmWindowFrame else {
            throw PresentationPreparationError.renderingFailed
        }
        try await confirmWindowFrame(request)
    }
}
