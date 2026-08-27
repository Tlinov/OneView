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

final class ImageCenteringClipView: NSClipView {
    override var mouseDownCanMoveWindow: Bool {
        true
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
