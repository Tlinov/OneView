import AppKit

extension ImageCanvasScrollView {
    func hasUsableScrollRange(along axis: MediaScrollAxis) -> Bool {
        guard windowTarget == nil,
              imagePointSize.width > 0,
              imagePointSize.height > 0
        else { return false }
        let visibleSize = documentVisibleRect.size
        let documentSize = contentScalingMode == .documentResize
            ? documentView?.frame.size ?? .zero
            : imagePointSize
        switch axis {
        case .horizontal:
            return documentSize.width > visibleSize.width + scrollTolerance
        case .vertical:
            return documentSize.height > visibleSize.height + scrollTolerance
        }
    }

    func viewportCanConsume(_ intent: MediaGestureIntent) -> Bool {
        let axis = intent.axis
        guard hasUsableScrollRange(along: axis) else { return false }
        let origin = contentView.bounds.origin
        let documentExtent = max(
            documentView?.frame.width ?? 0,
            documentView?.frame.height ?? 0,
            documentVisibleRect.width,
            documentVisibleRect.height,
            1
        )
        let proposedOrigin = ScrollViewportGeometry.proposedOrigin(
            horizontalDelta: axis == .horizontal
                ? intent.deviceDelta * documentExtent * max(magnification, 1)
                : 0,
            verticalDelta: axis == .vertical
                ? intent.deviceDelta * documentExtent * max(magnification, 1)
                : 0,
            from: origin,
            magnification: magnification,
            documentIsFlipped: documentView?.isFlipped == true
        )
        var proposedBounds = contentView.bounds
        proposedBounds.origin = proposedOrigin
        let constrained = contentView.constrainBoundsRect(proposedBounds).origin
        switch axis {
        case .horizontal:
            return abs(constrained.x - origin.x) > movementTolerance
        case .vertical:
            return abs(constrained.y - origin.y) > movementTolerance
        }
    }

    func navigationIsAvailable(_ swipe: NavigationSwipe) -> Bool {
        switch swipe {
        case let .horizontal(direction):
            horizontalNavigationEnabled && canNavigateHorizontally(direction)
        case let .vertical(direction):
            verticalPageNavigationEnabled
                && navigatePagesVertically != nil
                && canNavigatePagesVertically(direction)
        }
    }

    @discardableResult
    func panViewport(byWindowDelta delta: CGPoint) -> Bool {
        guard allowsScrollPanning else { return false }
        let origin = contentView.bounds.origin
        let proposedOrigin = ScrollViewportGeometry.proposedOrigin(
            horizontalDelta: delta.x,
            verticalDelta: -delta.y,
            from: origin,
            magnification: magnification,
            documentIsFlipped: documentView?.isFlipped == true
        )
        var proposedBounds = contentView.bounds
        proposedBounds.origin = proposedOrigin
        let constrained = contentView.constrainBoundsRect(proposedBounds).origin
        guard abs(constrained.x - origin.x) > movementTolerance
            || abs(constrained.y - origin.y) > movementTolerance
        else { return false }
        contentView.scroll(to: constrained)
        reflectScrolledClipView(contentView)
        return true
    }

    private var scrollTolerance: CGFloat {
        1 / max(
            magnification * (window?.backingScaleFactor ?? 1),
            0.01
        )
    }

    private var movementTolerance: CGFloat {
        scrollTolerance
    }
}
