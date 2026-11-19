import AppKit
@preconcurrency import WebKit

/// Static drawings have one native image on screen. During zoom it can show either
/// the whole drawing or an exact WebKit rendering of the visible part of the source.
@MainActor
final class SVGStaticDrawingSurface {
    private struct Viewport: Equatable {
        let size: CGSize
        let visible: CGRect
        let scale: CGFloat
        let backing: CGFloat
        let revision: UInt64

        func region(in size: CGSize) -> CGRect {
            let horizontal = size.width / self.size.width
            let vertical = size.height / self.size.height
            return visible.applying(CGAffineTransform(scaleX: horizontal, y: vertical))
        }
    }

    weak var resourceHandler: SVGResourceSchemeHandler?
    private var preview: NSImage?
    private var imageView: NSImageView?
    private var detail: (viewport: Viewport, image: NSImage)?
    private var target: Viewport?
    private var refinement: Task<Void, Never>?
    private var contentRevision: UInt64 = 0
    private var documentIsReady = false
    private var zoomed = false
    private(set) var isOpening = false

    var presentsZoom: Bool {
        zoomed && imageView != nil
    }

    var hasPreview: Bool {
        preview != nil
    }

    func remember(_ image: NSImage) {
        if let preview, imageView?.image === preview { imageView?.image = image }
        preview = image
    }

    func remember(_ image: CGImage) {
        remember(NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)))
    }

    func showOpening(_ image: CGImage, in canvas: SVGCanvasView) {
        remember(image)
        isOpening = true
        update(in: canvas)
    }

    func beginZoom(in canvas: SVGCanvasView) {
        zoomed = true
        update(in: canvas)
    }

    func documentDidLoad(in canvas: SVGCanvasView) {
        isOpening = false
        documentIsReady = true
        if zoomed { refresh(in: canvas) } else { removeView(from: canvas) }
    }

    func update(in canvas: SVGCanvasView) {
        guard isOpening || zoomed, let preview, !canvas.bounds.isEmpty else { return }
        let visible = canvas.visibleRect.intersection(canvas.bounds)
        let detailFrame = detail?.viewport.region(in: canvas.bounds.size)
        if let detail, let detailFrame, !visible.isEmpty, detailFrame.contains(visible) {
            display(detail.image, in: detailFrame, on: canvas)
        } else {
            display(preview, in: canvas.bounds, on: canvas)
        }
        guard documentIsReady, zoomed, let window = canvas.window, !visible.isEmpty,
              canvas.enclosingImageCanvasScrollView?.magnificationGestureIsActive != true
        else {
            target = nil
            return
        }
        let viewport = Viewport(
            size: canvas.bounds.size, visible: visible, scale: canvas.intendedMagnification,
            backing: window.backingScaleFactor, revision: contentRevision
        )
        guard target != viewport else { return }
        target = viewport
        guard detail?.viewport != viewport, refinement == nil else { return }
        refinement = Task { @MainActor [weak self, weak canvas] in
            guard let self, let canvas else { return }
            await refine(in: canvas)
        }
    }

    func refresh(in canvas: SVGCanvasView) {
        contentRevision &+= 1
        detail = nil
        target = nil
        update(in: canvas)
    }

    func invalidate(in canvas: SVGCanvasView) {
        refinement?.cancel()
        refinement = nil
        target = nil
        detail = nil
        preview = nil
        documentIsReady = false
        zoomed = false
        isOpening = false
        removeView(from: canvas)
    }

    private func refine(in canvas: SVGCanvasView) async {
        defer { refinement = nil }
        while !Task.isCancelled, let viewport = target, let resourceHandler {
            do {
                let image = try await SVGDrawingPixels.render(
                    in: canvas.renderingView, handler: resourceHandler, size: viewport.size,
                    rect: viewport.visible, backing: viewport.backing
                )
                try Task.checkCancellation()
                if viewport != target { continue }
                detail = (viewport, image)
                display(image, in: viewport.visible, on: canvas)
            } catch {
                if viewport != target { continue }
            }
            return
        }
    }

    private func display(_ image: NSImage, in frame: CGRect, on canvas: SVGCanvasView) {
        let view: NSImageView
        if let imageView {
            view = imageView
        } else {
            view = NSImageView(frame: frame)
            view.imageScaling = .scaleAxesIndependently
            view.setAccessibilityHidden(true)
            canvas.renderingView.alphaValue = 0
            canvas.addSubview(view, positioned: .below, relativeTo: canvas.inputSurface)
            imageView = view
        }
        if view.image !== image { view.image = image }
        if view.frame != frame { view.frame = frame }
    }

    private func removeView(from canvas: SVGCanvasView) {
        guard let imageView else { return }
        canvas.renderingView.alphaValue = 1
        imageView.removeFromSuperview()
        self.imageView = nil
    }
}
