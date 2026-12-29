import AppKit
import IOSurface
@preconcurrency import WebKit

struct SVGNativeSurfaceGeometry: Equatable {
    let rendererViewport: CGSize
    let visibleFrame: CGRect
}

/// The outer scroll view owns the camera. Interactive documents follow it in WebKit.
/// Static drawings can paint the visible region from the source at display resolution.
final class SVGCanvasView: NSView {
    typealias WindowFrameConfirmation = @MainActor (
        ImageCanvasWindowFrameRequest
    ) async throws -> Void

    let inputSurface = CanvasImageView()
    private(set) var installedView: WKWebView?
    let vectorSurface: SVGVectorSurface?
    weak var preparationHost: PresentationPreparationHostView?
    var nativeImage: IOSurface? {
        vectorSurface?.image
    }

    private var webView: WKWebView {
        renderingView
    }

    let staticDrawing = SVGStaticDrawingSurface()
    let frameProbe: WebKitFrameProbe
    let documentReadyTimeout: Duration
    private var fittedDrawingScale: CGFloat?
    private(set) var requiresAuthoredVector = false
    private(set) var viewportRevision: UInt64 = 0

    var showsOpeningImage: Bool {
        staticDrawing.isOpening
    }

    var confirmWindowFrame: WindowFrameConfirmation?
    var authoredDrawingFailed: (@MainActor (Error) -> Void)?
    private(set) var intendedMagnification: CGFloat = 1
    private(set) var presentsInteractiveDocument = false
    private var interactionMonitor: Any?
    private var interactiveMouseDownLocation: CGPoint?
    private var interactiveMouseDidDrag = false
    private var interactiveSingleClickTask: Task<Void, Never>?

    init(
        webView: WKWebView? = nil, vectorSurface: SVGVectorSurface? = nil,
        frameProbe: WebKitFrameProbe = WebKitFrameProbe(), policy: SVGReadinessPolicy = .production
    ) {
        self.vectorSurface = vectorSurface
        self.frameProbe = frameProbe
        documentReadyTimeout = policy.documentReadyTimeout
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true
        inputSurface.setAccessibilityRole(.image)
        inputSurface.frame = bounds
        inputSurface.autoresizingMask = []
        addSubview(inputSurface)
        if let webView { install(webView) }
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
        staticDrawing.update(in: self)
        vectorSurface?.viewportChanged(in: self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { preparationHost = nil }
        vectorSurface?.viewportChanged(in: self)
    }

    override func layout() {
        super.layout()
        synchronizeNativeSurfaceGeometry()
    }

    /// Canvas geometry and the remote renderer viewport are one synchronous
    /// value. Relying on a later AppKit autoresizing pass leaves WKWebView one
    /// gesture packet behind and exposes the previous surface at the edges.
    private func synchronizeNativeSurfaceGeometry(restoringDocument: Bool = false) {
        if inputSurface.frame != bounds { inputSurface.frame = bounds }
        vectorSurface?.viewportChanged(in: self)
        guard let webView = installedView, webView.superview === self else { return }
        // WebKit sends integer-point view sizes to its remote process. Rounding
        // down a fractional canvas cuts off rendered pixels on Retina displays.
        // The canvas is the exact visible clip; only the native drawable extent
        // is rounded up. The fixed logical SVG size and page scale stay intact.
        let drawable = CGRect(
            origin: bounds.origin,
            size: CGSize(width: ceil(bounds.width), height: ceil(bounds.height))
        )
        if restoringDocument || !staticDrawing.presentsZoom, webView.frame != drawable {
            webView.frame = drawable
            webView.layoutSubtreeIfNeeded()
        }
        staticDrawing.update(in: self)
    }

    func trackFittedDrawingScale() {
        if fittedDrawingScale == nil { fittedDrawingScale = intendedMagnification }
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

    /// Region rendering leaves WebKit at its fitted size. Rebuild both parts of
    /// the zoom behind the cover, then prove the visible region before exposing it.
    func confirmAuthoredDrawing(in visible: CGRect) async throws {
        guard let confirmWindowFrame else { throw CancellationError() }
        let revision = viewportRevision
        let scale = intendedMagnification
        _ = try await frameProbe.evaluateJavaScript(
            SVGOpeningImage.restoreAuthoredDrawing, in: webView,
            timeout: documentReadyTimeout
        )
        try Task.checkCancellation()
        guard revision == viewportRevision else { throw CancellationError() }
        synchronizeNativeSurfaceGeometry(restoringDocument: true)
        webView.setMagnification(scale, centeredAt: .zero)
        try await confirmWindowFrame(.init(rendererSize: bounds.size, documentRect: visible))
        try Task.checkCancellation()
        guard revision == viewportRevision else { throw CancellationError() }
        guard abs(webView.magnification - scale) <= max(0.000_001, scale * 0.000_001) else {
            throw PresentationPreparationError.renderingFailed
        }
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
        guard let installedView else {
            preconditionFailure("A native SVG has no browser until it needs a document")
        }
        return installedView
    }

    func install(_ view: WKWebView) {
        precondition(installedView == nil)
        installedView = view
        view.autoresizingMask = []
        view.setAccessibilityHidden(true)
        if nativeImage != nil { view.alphaValue = 0 }
        addSubview(view, positioned: .below, relativeTo: inputSurface)
        synchronizeNativeSurfaceGeometry()
        if intendedMagnification != 1 { reapplyIntendedMagnification() }
    }

    var renderingScale: CGFloat {
        installedView?.magnification ?? intendedMagnification
    }

    var nativeSurfaceGeometry: SVGNativeSurfaceGeometry {
        SVGNativeSurfaceGeometry(
            rendererViewport: installedView?.bounds.size ?? bounds.size,
            visibleFrame: installedView?.frame.intersection(bounds) ?? bounds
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
        guard let webView = installedView, webView.superview === self else { return }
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
            matching: [
                .scrollWheel,
                .magnify,
                .smartMagnify,
                .rotate,
                .keyDown,
                .leftMouseDown,
                .leftMouseDragged,
                .leftMouseUp,
            ]
        ) { [weak self] event in
            guard let self, let eventWindow = event.window else { return event }
            return routeInteractiveDocumentEvent(event, in: eventWindow)
        }
    }

    private func removeInteractionMonitor() {
        interactiveSingleClickTask?.cancel()
        interactiveSingleClickTask = nil
        interactiveMouseDownLocation = nil
        interactiveMouseDidDrag = false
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
        let eventLocation = locationInWindow ?? event.locationInWindow
        switch event.type {
        case .scrollWheel, .magnify, .smartMagnify, .rotate:
            guard eventTargetsWebDocument(
                in: window,
                locationInWindow: eventLocation
            ),
                let outerScrollView = enclosingImageCanvasScrollView
            else { return event }
            forwardPointerEvent(event, to: outerScrollView)
            return nil
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp:
            handleInteractiveMouseEvent(event, in: window, locationInWindow: eventLocation)
            return event
        case .keyDown:
            return routeInteractiveKeyDown(event, in: window)
        default:
            return event
        }
    }
}

private extension SVGCanvasView {
    func routeInteractiveKeyDown(_ event: NSEvent, in window: NSWindow) -> NSEvent? {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers == .command,
              event.charactersIgnoringModifiers?.lowercased() == "c",
              firstResponderBelongsToWebDocument(in: window)
        else { return event }
        inputSurface.copyContent(to: .general)
        return nil
    }

    func handleInteractiveMouseEvent(
        _ event: NSEvent,
        in window: NSWindow,
        locationInWindow: CGPoint
    ) {
        switch event.type {
        case .leftMouseDown:
            let targetsWeb = eventTargetsWebDocument(in: window, locationInWindow: locationInWindow)
            interactiveMouseDownLocation = targetsWeb ? locationInWindow : nil
            interactiveMouseDidDrag = false
        case .leftMouseDragged:
            guard let start = interactiveMouseDownLocation else { return }
            if hypot(locationInWindow.x - start.x, locationInWindow.y - start.y) >= 3 {
                interactiveMouseDidDrag = true
            }
        case .leftMouseUp:
            handleInteractiveMouseUp(event, in: window, locationInWindow: locationInWindow)
        default:
            break
        }
    }

    func handleInteractiveMouseUp(
        _ event: NSEvent,
        in window: NSWindow,
        locationInWindow: CGPoint
    ) {
        let hadPress = interactiveMouseDownLocation != nil
        let didDrag = interactiveMouseDidDrag
        interactiveMouseDownLocation = nil
        interactiveMouseDidDrag = false
        guard hadPress,
              !didDrag,
              eventTargetsWebDocument(in: window, locationInWindow: locationInWindow)
        else { return }
        if event.clickCount >= 2 {
            interactiveSingleClickTask?.cancel()
            interactiveSingleClickTask = nil
            let point = convert(locationInWindow, from: nil)
            inputSurface.performClickAction(count: 2, location: point)
        } else if event.clickCount == 1 {
            interactiveSingleClickTask?.cancel()
            interactiveSingleClickTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard let self, !Task.isCancelled else { return }
                inputSurface.performClickAction(count: 1)
            }
        }
    }

    func forwardPointerEvent(_ event: NSEvent, to outerScrollView: ImageCanvasScrollView) {
        switch event.type {
        case .scrollWheel: outerScrollView.scrollWheel(with: event)
        case .magnify: outerScrollView.magnify(with: event)
        case .smartMagnify: outerScrollView.smartMagnify(with: event)
        case .rotate: outerScrollView.rotate(with: event)
        default: break
        }
    }

    func eventTargetsWebDocument(
        in window: NSWindow,
        locationInWindow: CGPoint
    ) -> Bool {
        guard let webView = installedView, let target = window.contentViewHit(at: locationInWindow)
        else { return false }
        return target === webView || target.isDescendant(of: webView)
    }

    func firstResponderBelongsToWebDocument(in window: NSWindow) -> Bool {
        guard let webView = installedView, let responder = window.firstResponder as? NSView else { return false }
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
        vectorSurface?.viewportChanged(in: self)
        guard let webView = installedView, webView.superview === self, !staticDrawing.presentsZoom else { return }
        let tolerance = max(0.000_001, magnification * 0.000_001)
        guard abs(webView.magnification - magnification) > tolerance else { return }
        // The outer scroll view is the sole camera owner. WebKit receives the
        // same scale around its origin so its CSS viewport stays stable while
        // the vector page is rerasterized directly at the requested scale.
        webView.setMagnification(magnification, centeredAt: .zero)
    }

    func reapplyIntendedMagnification() {
        guard webView.superview === self, !staticDrawing.presentsZoom else { return }
        let magnification = intendedMagnification
        webView.setMagnification(magnification, centeredAt: .zero)
    }
}

extension SVGCanvasView: ImageCanvasDeferredWindowZoomParticipant {
    func imageCanvasConfirmWindowFrame(
        _ request: ImageCanvasWindowFrameRequest
    ) async throws {
        // The native drawing already covers the entire proposed window at this scale.
        if staticDrawing.presentsZoom { return }
        guard let confirmWindowFrame else {
            throw PresentationPreparationError.renderingFailed
        }
        try await confirmWindowFrame(request)
    }
}
