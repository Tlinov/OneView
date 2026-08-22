import AppKit

/// Keeps exactly one pending native presentation attached to the actual viewer
/// window while the committed surface continues to cover it.
final class PresentationPreparationHostView: NSView {
    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    func mount(_ presentation: PreparedPresentation?) {
        let nextCanvas: NSView? = switch presentation {
        case let .svg(svg):
            svg.canvasView
        case let .pdf(pdf):
            pdf.canvasView
        case let .systemPreview(systemPreview):
            systemPreview.canvasView
        case let .video(video):
            video.canvasView
        case let .text(document):
            document.presentationSurface.canvasView
        case .raster, nil:
            nil
        }
        if subviews.first === nextCanvas { return }
        subviews.forEach { $0.removeFromSuperview() }
        guard let nextCanvas else { return }
        nextCanvas.removeFromSuperview()
        nextCanvas.frame = bounds
        nextCanvas.autoresizingMask = [.width, .height]
        addSubview(nextCanvas)
    }
}
