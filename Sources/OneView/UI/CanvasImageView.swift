import AppKit

final class CanvasImageView: NSView, NSGestureRecognizerDelegate, ImageCanvasRotatable {
    var singleClick: () -> Void = {}
    var copyToPasteboard: ((NSPasteboard) -> Bool)?
    private var customPerformWindowDrag: ((NSEvent) -> Void)?
    var performWindowDrag: (NSEvent) -> Void {
        get {
            customPerformWindowDrag ?? { event in
                event.window?.performDrag(with: event)
            }
        }
        set {
            customPerformWindowDrag = newValue
        }
    }

    var assetURL: URL?
    private(set) var quarterTurns: Int = 0
    private var rotatedLayer: CALayer?
    private var isPanningViewport = false
    private var didPanDuringMouseDrag = false
    private var didDragWindow = false
    private var pendingWindowDragEvent: NSEvent?
    private var pendingSingleClickTask: Task<Void, Never>?
    private var lastPanWindowLocation: CGPoint = .zero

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
            updateDisplayedContents()
        }
    }

    /// Only a pasteboard consumer needs an oriented bitmap. The screen uses
    /// the current source directly, including during animated playback.
    var renderedImage: CGImage? {
        guard let displayedImage else { return nil }
        return RasterBitmapTransform.rotated(displayedImage, quarterTurns: quarterTurns)
    }

    override func layout() {
        super.layout()
        if let rotatedLayer { positionRotatedLayer(rotatedLayer) }
    }

    func imageCanvasSetQuarterTurns(_ quarterTurns: Int) {
        let normalized = ((quarterTurns % 4) + 4) % 4
        guard self.quarterTurns != normalized else { return }
        self.quarterTurns = normalized
        configureLayerIfNeeded()
        updateDisplayedContents()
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
        (enclosingScrollView as? ImageCanvasScrollView)?.allowsScrollPanning != true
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
        if event.clickCount >= 2 {
            pendingSingleClickTask?.cancel()
            pendingSingleClickTask = nil
        }
        let canPan = (enclosingScrollView as? ImageCanvasScrollView)?.allowsScrollPanning == true
            && !event.modifierFlags.contains(.command)
        if canPan {
            isPanningViewport = true
            didPanDuringMouseDrag = false
            didDragWindow = false
            pendingWindowDragEvent = nil
            lastPanWindowLocation = event.locationInWindow
            return
        }
        isPanningViewport = false
        didPanDuringMouseDrag = false
        didDragWindow = false
        lastPanWindowLocation = event.locationInWindow
        if let customPerformWindowDrag {
            pendingWindowDragEvent = nil
            customPerformWindowDrag(event)
        } else {
            pendingWindowDragEvent = event
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if !isPanningViewport {
            guard let dragEvent = pendingWindowDragEvent else {
                super.mouseDragged(with: event)
                return
            }
            let current = event.locationInWindow
            let distance = hypot(
                current.x - lastPanWindowLocation.x,
                current.y - lastPanWindowLocation.y
            )
            guard distance >= 2 else { return }
            pendingSingleClickTask?.cancel()
            pendingSingleClickTask = nil
            pendingWindowDragEvent = nil
            didDragWindow = true
            performWindowDrag(dragEvent)
            return
        }
        guard let scrollView = enclosingScrollView as? ImageCanvasScrollView else {
            super.mouseDragged(with: event)
            return
        }
        let current = event.locationInWindow
        let delta = CGPoint(
            x: current.x - lastPanWindowLocation.x,
            y: current.y - lastPanWindowLocation.y
        )
        lastPanWindowLocation = current
        let didPan = hypot(delta.x, delta.y) > 0.5 && scrollView.panViewport(byWindowDelta: delta)
        if didPan {
            pendingSingleClickTask?.cancel()
            pendingSingleClickTask = nil
            didPanDuringMouseDrag = true
            NSCursor.closedHand.set()
        }
    }

    override func mouseUp(with event: NSEvent) {
        pendingWindowDragEvent = nil
        if isPanningViewport {
            isPanningViewport = false
            NSCursor.arrow.set()
        }
        guard !didPanDuringMouseDrag, !didDragWindow else {
            didPanDuringMouseDrag = false
            didDragWindow = false
            return
        }
        guard customPerformWindowDrag == nil else { return }
        if event.clickCount >= 2 {
            pendingSingleClickTask?.cancel()
            pendingSingleClickTask = nil
            let location = convert(event.locationInWindow, from: nil)
            performClickAction(count: 2, location: location)
        } else if event.clickCount == 1 {
            pendingSingleClickTask?.cancel()
            pendingSingleClickTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard let self, !Task.isCancelled else { return }
                performClickAction(count: 1)
            }
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        guard let scrollView = enclosingScrollView as? ImageCanvasScrollView,
              scrollView.allowsScrollPanning
        else {
            super.otherMouseDown(with: event)
            return
        }
        isPanningViewport = true
        lastPanWindowLocation = event.locationInWindow
    }

    override func otherMouseDragged(with event: NSEvent) {
        guard isPanningViewport,
              let scrollView = enclosingScrollView as? ImageCanvasScrollView
        else {
            super.otherMouseDragged(with: event)
            return
        }
        let current = event.locationInWindow
        let delta = CGPoint(
            x: current.x - lastPanWindowLocation.x,
            y: current.y - lastPanWindowLocation.y
        )
        lastPanWindowLocation = current
        scrollView.panViewport(byWindowDelta: delta)
    }

    override func otherMouseUp(with event: NSEvent) {
        if isPanningViewport {
            isPanningViewport = false
            return
        }
        super.otherMouseUp(with: event)
    }

    @objc func copy(_: Any?) {
        copyContent(to: .general)
    }

    func copyContent(to pasteboard: NSPasteboard) {
        if copyToPasteboard?(pasteboard) == true { return }
        var objects: [any NSPasteboardWriting] = []
        if let image = renderedImage {
            let sourceSize = (enclosingScrollView as? ImageCanvasScrollView)?.imagePointSize ?? .zero
            objects.append(NSImage(
                cgImage: image,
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

    func performClickAction(count: Int, location: CGPoint? = nil) {
        switch count {
        case 1:
            singleClick()
        case 2:
            (enclosingScrollView as? ImageCanvasScrollView)?.toggleActualSize(centeredAt: location)
        default:
            break
        }
    }

    override func menu(for _: NSEvent) -> NSMenu? {
        makeContextMenu()
    }
}

extension CanvasImageView {
    private func makeContextMenu() -> NSMenu? {
        guard enclosingScrollView is ImageCanvasScrollView else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let canCopy = displayedImage != nil || copyToPasteboard != nil || assetURL != nil
        let copyItem = NSMenuItem(
            title: OneViewL10n.string("menu.edit.copy"),
            action: #selector(copy(_:)),
            keyEquivalent: ""
        )
        copyItem.target = self
        copyItem.isEnabled = canCopy
        menu.addItem(copyItem)

        let commands: [(String, ViewerControls.Command)] = [
            ("menu.view.fit", .fit),
            ("menu.view.actual_size", .actualSize),
            ("menu.view.zoom_in", .zoomIn),
            ("menu.view.zoom_out", .zoomOut),
            ("menu.view.rotate_left", .rotateLeft),
            ("menu.view.rotate_right", .rotateRight),
        ]
        for (titleKey, command) in commands {
            let item = NSMenuItem(
                title: OneViewL10n.string(titleKey),
                action: #selector(performContextCommand(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = command
            menu.addItem(item)
        }
        return menu
    }

    @objc private func performContextCommand(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? ViewerControls.Command else { return }
        (enclosingScrollView as? ImageCanvasScrollView)?.perform(command)
    }

    private func updateDisplayedContents() {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer.preferredDynamicRange = (displayedImage?.contentHeadroom ?? 1) > 1
            ? .automatic
            : .standard
        guard quarterTurns != 0, let displayedImage else {
            rotatedLayer?.contents = nil
            rotatedLayer?.removeFromSuperlayer()
            rotatedLayer = nil
            layer.contents = displayedImage
            return
        }
        layer.contents = nil
        let surface = rotatedLayer ?? CALayer()
        if surface.superlayer !== layer {
            surface.magnificationFilter = layer.magnificationFilter
            surface.minificationFilter = layer.minificationFilter
            layer.addSublayer(surface)
            rotatedLayer = surface
        }
        surface.preferredDynamicRange = layer.preferredDynamicRange
        surface.contents = displayedImage
        positionRotatedLayer(surface)
    }

    private func positionRotatedLayer(_ surface: CALayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let size = ImageSourceGeometry.rotatedSize(bounds.size, quarterTurns: quarterTurns)
        surface.bounds = CGRect(origin: .zero, size: size)
        surface.position = CGPoint(x: bounds.midX, y: bounds.midY)
        let direction: CGFloat = layer?.isGeometryFlipped == true ? 1 : -1
        surface.setAffineTransform(CGAffineTransform(rotationAngle: direction * CGFloat(quarterTurns) * .pi / 2))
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
            action: #selector(handleDoubleClick(_:))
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
        if didPanDuringMouseDrag || didDragWindow {
            didPanDuringMouseDrag = false
            didDragWindow = false
            return
        }
        performClickAction(count: 1)
    }

    @objc private func handleDoubleClick(_ recognizer: NSClickGestureRecognizer) {
        didPanDuringMouseDrag = false
        didDragWindow = false
        performClickAction(count: 2, location: recognizer.location(in: self))
    }

    func gestureRecognizerShouldBegin(_: NSGestureRecognizer) -> Bool {
        false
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
