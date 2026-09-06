import AppKit
@preconcurrency import WebKit

struct SVGNativeSurfaceGeometry: Equatable {
    let rendererViewport: CGSize
    let visibleFrame: CGRect
}

/// One responsive WebKit vector surface. The outer canvas owns zoom by changing
/// this view's size; the WebView always fills it at identity magnification.
/// No second page-scale or layer-transform timeline can separate the SVG from
/// its AppKit viewport.
final class SVGCanvasView: NSView {
    let inputSurface = CanvasImageView()
    private let webView: WKWebView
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
        webView.setAccessibilityHidden(true)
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
        webView.frame = bounds
        inputSurface.frame = bounds
    }

    var renderingView: WKWebView {
        webView
    }

    var nativeSurfaceGeometry: SVGNativeSurfaceGeometry {
        SVGNativeSurfaceGeometry(
            rendererViewport: webView.bounds.size,
            visibleFrame: webView.frame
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
