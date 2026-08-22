import AppKit

/// Keeps exactly one pending native presentation attached to the actual viewer
/// window while the committed surface continues to cover it.
final class SVGPreparationHostView: NSView {
    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    func mount(_ presentation: PreparedPresentation?) {
        let nextCanvas: SVGCanvasView? = if case let .svg(svg) = presentation {
            svg.canvasView
        } else {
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
