import AppKit

final class CanvasImageView: NSView, NSGestureRecognizerDelegate {
    var singleClick: () -> Void = {}
    var copyToPasteboard: ((NSPasteboard) -> Bool)?
    var performWindowDrag: (NSEvent) -> Void = { event in
        event.window?.performDrag(with: event)
    }

    var assetURL: URL?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configurePointerGestures()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configurePointerGestures()
    }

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

    override var mouseDownCanMoveWindow: Bool {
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

    override func mouseDown(with event: NSEvent) {
        performWindowDrag(event)
    }

    @objc func copy(_: Any?) {
        copyContent(to: .general)
    }

    func copyContent(to pasteboard: NSPasteboard) {
        if copyToPasteboard?(pasteboard) == true { return }
        var objects: [any NSPasteboardWriting] = []
        if let displayedImage {
            let sourceSize = (enclosingScrollView as? ImageCanvasScrollView)?.imagePointSize ?? .zero
            objects.append(NSImage(
                cgImage: displayedImage,
                size: sourceSize == .zero ? frame.size : sourceSize
            ))
        }
        if let assetURL {
            objects.append(assetURL as NSURL)
        }
        guard !objects.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects(objects)
    }

    func performClickAction(count: Int) {
        switch count {
        case 1:
            singleClick()
        case 2:
            (enclosingScrollView as? ImageCanvasScrollView)?.toggleActualSize()
        default:
            break
        }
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

    private func configurePointerGestures() {
        let doubleClick = NSClickGestureRecognizer(
            target: self,
            action: #selector(handleDoubleClick)
        )
        doubleClick.numberOfClicksRequired = 2
        doubleClick.delaysPrimaryMouseButtonEvents = false
        doubleClick.delegate = self

        let singleClick = NSClickGestureRecognizer(
            target: self,
            action: #selector(handleSingleClick)
        )
        singleClick.numberOfClicksRequired = 1
        singleClick.delaysPrimaryMouseButtonEvents = false
        singleClick.delegate = self

        addGestureRecognizer(singleClick)
        addGestureRecognizer(doubleClick)
    }

    @objc private func handleSingleClick() {
        performClickAction(count: 1)
    }

    @objc private func handleDoubleClick() {
        performClickAction(count: 2)
    }

    func gestureRecognizer(
        _ gestureRecognizer: NSGestureRecognizer,
        shouldRequireFailureOf otherGestureRecognizer: NSGestureRecognizer
    ) -> Bool {
        guard let click = gestureRecognizer as? NSClickGestureRecognizer,
              let otherClick = otherGestureRecognizer as? NSClickGestureRecognizer
        else { return false }
        return click.numberOfClicksRequired == 1
            && otherClick.numberOfClicksRequired == 2
    }
}
