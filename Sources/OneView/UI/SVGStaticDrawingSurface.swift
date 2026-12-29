import AppKit
@preconcurrency import WebKit

/// Static drawings have one native image on screen. During zoom it can show either
/// the whole drawing or an exact WebKit rendering of the visible part of the source.
@MainActor
final class SVGStaticDrawingSurface {
    private enum DetailMode {
        case regions
        case restoringDocument
        case document
    }

    private struct Viewport: Equatable {
        let size: CGSize
        let visible: CGRect
        let scale: CGFloat
        let backing: CGFloat
        let contentRevision: UInt64
        let viewportRevision: UInt64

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
    private var mode = DetailMode.regions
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
        guard mode == .regions else { return }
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
        guard mode != .document else { return }
        zoomed = true
        update(in: canvas)
    }

    func documentWillLoad() {
        refinement?.cancel()
        refinement = nil
        target = nil
        detail = nil
        documentIsReady = false
        contentRevision &+= 1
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
            backing: window.backingScaleFactor, contentRevision: contentRevision,
            viewportRevision: canvas.viewportRevision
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
        documentWillLoad()
        preview = nil
        zoomed = false
        isOpening = false
        removeView(from: canvas)
    }

    private func refine(in canvas: SVGCanvasView) async {
        // A cancelled worker may resume after a new navigation already owns this slot.
        defer { if !Task.isCancelled { refinement = nil } }
        while !Task.isCancelled, let viewport = target, let resourceHandler {
            do {
                if mode == .restoringDocument {
                    try await canvas.confirmAuthoredDrawing(in: viewport.visible)
                    try Task.checkCancellation()
                    guard viewport == target else { continue }
                    mode = .document
                    zoomed = false
                    target = nil
                    preview = nil
                    removeView(from: canvas)
                    return
                }
                let image = try await SVGDrawingPixels.render(
                    in: canvas, handler: resourceHandler, size: viewport.size,
                    rect: viewport.visible, backing: viewport.backing
                )
                try Task.checkCancellation()
                if viewport != target { continue }
                detail = (viewport, image)
                display(image, in: viewport.visible, on: canvas)
                return
            } catch {
                guard !Task.isCancelled else { return }
                if viewport != target { continue }
                if mode == .restoringDocument {
                    documentIsReady = false
                    target = nil
                    canvas.authoredDrawingFailed?(error)
                    return
                }
                // Keep the last complete cover until the authored SVG is proven
                // at the actual zoom. Never retry a broken transport on every pan.
                mode = .restoringDocument
                detail = nil
            }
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
