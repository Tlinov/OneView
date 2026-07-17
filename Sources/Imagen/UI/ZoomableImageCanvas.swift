import AppKit
import SwiftUI

struct ZoomableImageCanvas: NSViewRepresentable {
    let image: CGImage
    let sourcePixelSize: CGSize
    let command: CanvasCommandRequest
    let resizeWindow: (CGFloat) -> WindowZoomResult
    let accessibilityName: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> CenteredImageScrollView {
        let scrollView = CenteredImageScrollView()
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.allowsMagnification = true
        scrollView.resizeWindow = resizeWindow
        scrollView.autohidesScrollers = true
        let clipView = CenteringClipView()
        clipView.drawsBackground = false
        clipView.backgroundColor = .clear
        scrollView.contentView = clipView

        let imageView = PannableImageView()
        imageView.scrollView = scrollView
        imageView.setAccessibilityRole(.image)
        scrollView.documentView = imageView
        context.coordinator.imageView = imageView
        context.coordinator.scrollView = scrollView
        return scrollView
    }

    func updateNSView(_ scrollView: CenteredImageScrollView, context: Context) {
        scrollView.resizeWindow = resizeWindow
        guard let imageView = context.coordinator.imageView else { return }
        imageView.displayedImage = image
        imageView.setAccessibilityLabel(accessibilityName)

        let pointSize = CanvasGeometry.naturalPointSize(
            pixelSize: sourcePixelSize,
            backingScale: scrollView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        )
        let safeSize = CGSize(
            width: max(pointSize.width, 1),
            height: max(pointSize.height, 1)
        )
        if imageView.frame.size != safeSize {
            imageView.frame = CGRect(origin: .zero, size: safeSize)
            context.coordinator.needsInitialFit = true
        }

        scrollView.sourcePixelSize = safeSize

        if context.coordinator.needsInitialFit {
            context.coordinator.needsInitialFit = false
            DispatchQueue.main.async { scrollView.fitImage() }
        }

        if context.coordinator.lastCommandID != command.id {
            context.coordinator.lastCommandID = command.id
            DispatchQueue.main.async {
                switch command.command {
                case .fit: scrollView.fitImage()
                case .actualSize: scrollView.showActualSize()
                case .zoomIn: scrollView.changeMagnification(by: 1.25)
                case .zoomOut: scrollView.changeMagnification(by: 0.8)
                case let .zoomBy(factor): scrollView.changeMagnification(by: factor)
                case let .fitThenZoom(factor):
                    scrollView.fitImage()
                    scrollView.changeMagnification(by: factor)
                }
            }
        }
    }

    final class Coordinator {
        weak var imageView: PannableImageView?
        weak var scrollView: CenteredImageScrollView?
        var lastCommandID: UUID?
        var needsInitialFit = true
    }
}

final class CenteredImageScrollView: NSScrollView {
    var sourcePixelSize: CGSize = .zero
    var resizeWindow: ((CGFloat) -> WindowZoomResult)?
    private var fittedMagnification: CGFloat = 1
    private var windowFirstMagnification = WindowFirstMagnification()

    override func layout() {
        let wasFitted = abs(magnification - fittedMagnification) < 0.002
        super.layout()
        if wasFitted, sourcePixelSize != .zero {
            fitImage()
        }
    }

    override func magnify(with event: NSEvent) {
        if event.phase.contains(.began) {
            windowFirstMagnification.begin()
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            windowFirstMagnification.end()
            return
        }

        let action = windowFirstMagnification.update(magnification: event.magnification) { [weak self] factor in
            self?.resizeWindow?(factor) ?? WindowZoomResult(
                resizedWindow: false,
                canvasFactor: factor
            )
        }
        switch action {
        case .waiting:
            break
        case .resizedWindow:
            fitImage()
        case let .resizedWindowAndZoomCanvas(factor):
            fitImage()
            let center = documentView?.convert(event.locationInWindow, from: nil)
            changeMagnification(by: factor, centeredAt: center)
        case let .zoomCanvas(factor):
            let center = documentView?.convert(event.locationInWindow, from: nil)
            changeMagnification(by: factor, centeredAt: center)
        }
    }

    func fitImage() {
        guard sourcePixelSize.width > 0, sourcePixelSize.height > 0 else { return }
        let viewport = contentSize
        guard viewport.width > 0, viewport.height > 0 else { return }
        let scale = CanvasGeometry.fittedMagnification(
            sourcePixelSize: sourcePixelSize,
            viewport: viewport
        )
        minMagnification = min(scale, 0.05)
        maxMagnification = max(16, 1 / max(scale, 0.01))
        fittedMagnification = scale
        setMagnification(scale, centeredAt: CGPoint(x: sourcePixelSize.width / 2, y: sourcePixelSize.height / 2))
    }

    func showActualSize() {
        let center = CGPoint(x: sourcePixelSize.width / 2, y: sourcePixelSize.height / 2)
        setMagnification(1, centeredAt: center)
    }

    func changeMagnification(by factor: CGFloat, centeredAt point: CGPoint? = nil) {
        let viewportCenter = point ?? CGPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY)
        let next = min(max(magnification * factor, minMagnification), maxMagnification)
        setMagnification(next, centeredAt: viewportCenter)
    }
}

final class CenteringClipView: NSClipView {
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

final class PannableImageView: NSView {
    weak var scrollView: NSScrollView?
    private var dragStart: NSPoint?
    private var scrollStart: NSPoint?

    var displayedImage: CGImage? {
        didSet {
            wantsLayer = true
            layer?.contents = displayedImage
            layer?.contentsGravity = .resize
            layer?.magnificationFilter = .linear
            layer?.minificationFilter = .trilinear
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }

    override var isFlipped: Bool {
        true
    }

    override var isOpaque: Bool {
        false
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let scrollView = scrollView as? CenteredImageScrollView {
            if abs(scrollView.magnification - 1) < 0.01 {
                scrollView.fitImage()
            } else {
                scrollView.showActualSize()
            }
            return
        }
        dragStart = event.locationInWindow
        scrollStart = scrollView?.contentView.bounds.origin
    }

    override func mouseDragged(with event: NSEvent) {
        guard let scrollView, let dragStart, let scrollStart else { return }
        let delta = NSPoint(
            x: event.locationInWindow.x - dragStart.x,
            y: event.locationInWindow.y - dragStart.y
        )
        scrollView.contentView.scroll(to: NSPoint(
            x: scrollStart.x - delta.x,
            y: scrollStart.y + delta.y
        ))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    override func mouseUp(with _: NSEvent) {
        dragStart = nil
        scrollStart = nil
    }
}
