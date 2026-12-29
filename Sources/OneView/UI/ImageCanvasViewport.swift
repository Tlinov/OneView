import AppKit

enum ImageCanvasWindowTargetKind: Equatable {
    case animatedSurfaceDeformation
    case preparedWindowResize

    var deformsNativeSurface: Bool {
        self == .animatedSurfaceDeformation
    }
}

struct ImageCanvasWindowSurfaceTransition: Equatable {
    let revision: UInt64
    let targetViewport: CGSize
}

enum ImageCanvasWindowSurfaceTransitionChange: Equatable {
    case active(ImageCanvasWindowSurfaceTransition)
    case retired(revision: UInt64)
}

struct ImageCanvasWindowTarget {
    let revision: UInt64
    let viewport: CGSize
    let visibleFrame: CGRect?
    let kind: ImageCanvasWindowTargetKind

    var surfaceTransition: ImageCanvasWindowSurfaceTransition? {
        guard kind.deformsNativeSurface else { return nil }
        return ImageCanvasWindowSurfaceTransition(
            revision: revision,
            targetViewport: viewport
        )
    }
}

final class ImageCenteringClipView: NSClipView, NSGestureRecognizerDelegate {
    private var pendingWindowDragEvent: NSEvent?
    private var pendingSingleClickTask: Task<Void, Never>?
    private var dragStartLocation: CGPoint = .zero
    private var didDragWindow = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureBackgroundClickRecognizers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureBackgroundClickRecognizers()
    }

    override var mouseDownCanMoveWindow: Bool {
        true
    }

    func cancelDocumentClick() {
        pendingSingleClickTask?.cancel()
        pendingSingleClickTask = nil
        pendingWindowDragEvent = nil
        didDragWindow = false
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 {
            pendingSingleClickTask?.cancel()
            pendingSingleClickTask = nil
        }
        didDragWindow = false
        dragStartLocation = event.locationInWindow
        pendingWindowDragEvent = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragEvent = pendingWindowDragEvent else {
            super.mouseDragged(with: event)
            return
        }
        let current = event.locationInWindow
        let distance = hypot(
            current.x - dragStartLocation.x,
            current.y - dragStartLocation.y
        )
        guard distance >= 2 else { return }
        pendingSingleClickTask?.cancel()
        pendingSingleClickTask = nil
        pendingWindowDragEvent = nil
        didDragWindow = true
        event.window?.performDrag(with: dragEvent)
    }

    override func mouseUp(with event: NSEvent) {
        guard pendingWindowDragEvent != nil || didDragWindow else { return }
        pendingWindowDragEvent = nil
        guard !didDragWindow else {
            didDragWindow = false
            return
        }
        if event.clickCount >= 2 {
            pendingSingleClickTask?.cancel()
            pendingSingleClickTask = nil
            (enclosingScrollView as? ImageCanvasScrollView)?.toggleActualSize(centeredAt: nil)
        } else if event.clickCount == 1 {
            pendingSingleClickTask?.cancel()
            pendingSingleClickTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard let self, !Task.isCancelled else { return }
                (enclosingScrollView as? ImageCanvasScrollView)?.singleClick()
            }
        }
    }

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposedBounds)
        guard let documentView else { return bounds }

        if documentView.frame.width < bounds.width {
            bounds.origin.x = -(bounds.width - documentView.frame.width) / 2
        }
        if documentView.frame.height < bounds.height {
            bounds.origin.y = -(bounds.height - documentView.frame.height) / 2
        }
        return bounds
    }

    private func configureBackgroundClickRecognizers() {
        let doubleClick = NSClickGestureRecognizer(
            target: self,
            action: #selector(handleBackgroundDoubleClick)
        )
        doubleClick.numberOfClicksRequired = 2
        doubleClick.delaysPrimaryMouseButtonEvents = false
        doubleClick.delegate = self

        let singleClick = NSClickGestureRecognizer(
            target: self,
            action: #selector(handleBackgroundSingleClick)
        )
        singleClick.numberOfClicksRequired = 1
        singleClick.delaysPrimaryMouseButtonEvents = false
        singleClick.delegate = self

        addGestureRecognizer(singleClick)
        addGestureRecognizer(doubleClick)
    }

    @objc private func handleBackgroundSingleClick() {
        if didDragWindow {
            didDragWindow = false
            return
        }
        (enclosingScrollView as? ImageCanvasScrollView)?.singleClick()
    }

    @objc private func handleBackgroundDoubleClick() {
        didDragWindow = false
        (enclosingScrollView as? ImageCanvasScrollView)?.toggleActualSize(centeredAt: nil)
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

extension NSView {
    var enclosingImageCanvasScrollView: ImageCanvasScrollView? {
        var candidate = superview
        while let view = candidate {
            if let scrollView = view as? ImageCanvasScrollView { return scrollView }
            candidate = view.superview
        }
        return nil
    }
}
