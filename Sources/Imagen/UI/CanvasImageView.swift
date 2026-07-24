import AppKit

final class CanvasImageView: NSView {
    private var isPointerInteractionActive = false
    private var didDrag = false

    var singleClick: () -> Void = {}
    var assetURL: URL?

    var displayedImage: CGImage? {
        didSet {
            configureLayerIfNeeded()
            guard displayedImage !== oldValue else { return }
            layer?.contents = displayedImage
            layer?.preferredDynamicRange = (displayedImage?.contentHeadroom ?? 1) > 1
                ? .automatic
                : .standard
        }
    }

    override var isFlipped: Bool {
        true
    }

    override var isOpaque: Bool {
        false
    }

    override var acceptsFirstResponder: Bool {
        true
    }

    private var didClaimInitialFocus = false
    private var didConfigureLayer = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !didClaimInitialFocus else { return }
        didClaimInitialFocus = true
        window.makeFirstResponder(self)
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    @objc func copy(_: Any?) {
        copyContent(to: .general)
    }

    func copyContent(to pasteboard: NSPasteboard) {
        var objects: [any NSPasteboardWriting] = []
        if let displayedImage {
            objects.append(NSImage(cgImage: displayedImage, size: frame.size))
        }
        if let assetURL {
            objects.append(assetURL as NSURL)
        }
        guard !objects.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects(objects)
    }

    override func mouseDown(with event: NSEvent) {
        guard let scrollView = enclosingScrollView as? ImageCanvasScrollView else { return }
        if event.clickCount == 2 {
            resetPointerInteraction()
            scrollView.toggleActualSize()
            return
        }
        guard event.clickCount == 1 else {
            resetPointerInteraction()
            return
        }

        didDrag = false
        isPointerInteractionActive = true
        scrollView.beginPointerPan(at: event.locationInWindow)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let scrollView = enclosingScrollView as? ImageCanvasScrollView,
              isPointerInteractionActive
        else { return }
        didDrag = true
        scrollView.updatePointerPan(to: event.locationInWindow)
    }

    override func mouseUp(with event: NSEvent) {
        let isSingleClick = isPointerInteractionActive && !didDrag && event.clickCount == 1
        (enclosingScrollView as? ImageCanvasScrollView)?.endPointerPan()
        resetPointerInteraction()
        if isSingleClick {
            singleClick()
        }
    }

    private func resetPointerInteraction() {
        isPointerInteractionActive = false
        didDrag = false
    }

    private func configureLayerIfNeeded() {
        guard !didConfigureLayer else { return }
        didConfigureLayer = true
        wantsLayer = true
        layer?.contentsGravity = .resize
        layer?.magnificationFilter = .linear
        layer?.minificationFilter = .trilinear
        layer?.backgroundColor = NSColor.clear.cgColor
    }
}
