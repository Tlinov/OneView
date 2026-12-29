import AppKit

/// Stages one presentation while the previous document remains visible.
/// A native SVG can draw into an independent surface. Only a live document
/// needs a temporary place in the window's view hierarchy.
package final class PresentationPreparationHostView: NSView {
    private weak var pendingDrawing: SVGCanvasView?

    package var stagedCanvas: NSView? {
        pendingDrawing ?? subviews.first
    }

    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override package func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    /// Only the display scale is needed to rasterize a fixed native viewport.
    /// Keep a reservation so a fallback cannot displace the next selection.
    package func stageDrawing(_ svg: SVGPresentationController, viewport: CGSize) {
        let canvas = svg.canvasView
        guard let window else {
            mount(.svg(svg), viewport: viewport)
            return
        }
        let size = svg.stageInitialViewport(viewport, backingScale: window.backingScaleFactor)
        guard canvas.vectorSurface?.enabled == true, canvas.installedView == nil,
              canvas.superview == nil
        else {
            mount(.svg(svg), viewport: size)
            return
        }
        mount(nil)
        pendingDrawing = canvas
        canvas.preparationHost = self
    }

    /// Recheck ownership when a drawing exceeds its transient memory
    /// budget or otherwise needs WebKit to render the original document.
    func attachForDocument(_ svg: SVGPresentationController) throws {
        let canvas = svg.canvasView
        guard pendingDrawing === canvas, canvas.preparationHost === self,
              window != nil, canvas.superview == nil
        else {
            throw CancellationError()
        }
        mount(.svg(svg), viewport: canvas.bounds.size)
    }

    package func mount(
        _ presentation: PreparedPresentation?,
        viewport: CGSize? = nil
    ) {
        pendingDrawing = nil
        let nextCanvas = canvas(for: presentation)
        if let nextCanvas, subviews.first === nextCanvas {
            if let viewport, nextCanvas.frame.size != viewport {
                nextCanvas.frame.size = viewport
            }
            return
        }
        subviews.forEach { $0.removeFromSuperview() }
        guard let nextCanvas else { return }
        nextCanvas.removeFromSuperview()
        nextCanvas.frame = CGRect(origin: .zero, size: viewport ?? bounds.size)
        nextCanvas.autoresizingMask = viewport == nil ? [.width, .height] : []
        addSubview(nextCanvas)
    }

    /// SwiftUI takes this same native view on mount. Keep it attached to the
    /// window during the intervening run loop so its rendered layers survive.
    package func unmount(preserving presentation: PreparedPresentation?) {
        guard let stagedCanvas else { return }
        pendingDrawing = nil
        if stagedCanvas.superview === self, stagedCanvas !== canvas(for: presentation) {
            stagedCanvas.removeFromSuperview()
        }
    }

    private func canvas(for presentation: PreparedPresentation?) -> NSView? {
        switch presentation {
        case let .svg(svg):
            svg.canvasView
        case let .pdf(pdf):
            pdf.canvasView
        case let .systemPreview(systemPreview):
            systemPreview.canvasView
        case let .video(video):
            video.canvasView
        case let .text(presentation):
            presentation.canvasView
        case .raster, nil:
            nil
        }
    }
}
