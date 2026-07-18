import AppKit

final class CanvasImageView: NSView {
    private var dragStart: NSPoint?
    private var scrollStart: NSPoint?
    private var didDrag = false

    var singleClick: () -> Void = {}
    var assetURL: URL?

    var displayedImage: CGImage? {
        didSet {
            wantsLayer = true
            layer?.contents = displayedImage
            layer?.contentsGravity = .resize
            layer?.magnificationFilter = .linear
            layer?.minificationFilter = .trilinear
            layer?.backgroundColor = NSColor.clear.cgColor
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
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
        dragStart = event.locationInWindow
        scrollStart = scrollView.contentView.bounds.origin
    }

    override func mouseDragged(with event: NSEvent) {
        guard let scrollView = enclosingScrollView, let dragStart, let scrollStart else { return }
        didDrag = true
        let delta = NSPoint(
            x: event.locationInWindow.x - dragStart.x,
            y: event.locationInWindow.y - dragStart.y
        )
        scrollView.contentView.scroll(to: NSPoint(
            x: scrollStart.x - delta.x,
            y: scrollStart.y + delta.y
        ))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    override func mouseUp(with event: NSEvent) {
        let isSingleClick = dragStart != nil && !didDrag && event.clickCount == 1
        resetPointerInteraction()
        if isSingleClick {
            singleClick()
        }
    }

    private func resetPointerInteraction() {
        dragStart = nil
        scrollStart = nil
        didDrag = false
    }
}
