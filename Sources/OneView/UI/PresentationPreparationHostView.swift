import AppKit

/// Keeps exactly one pending native presentation attached to the actual viewer
/// window while the committed surface continues to cover it.
package final class PresentationPreparationHostView: NSView {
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

    package func mount(
        _ presentation: PreparedPresentation?,
        viewport: CGSize? = nil
    ) {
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
        guard let mounted = subviews.first, mounted !== canvas(for: presentation) else { return }
        mounted.removeFromSuperview()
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
