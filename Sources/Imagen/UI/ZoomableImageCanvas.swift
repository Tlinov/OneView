import AppKit
import SwiftUI

struct ZoomableImageCanvas: NSViewRepresentable {
    let image: CGImage
    let presentationID: MediaPresentationID
    let sourcePixelSize: CGSize
    let isResolutionIndependent: Bool
    let command: ViewerControls.Event?
    let resizeWindow: (CGFloat) -> Bool
    let navigateHorizontally: (NavigationDirection) -> Void
    let navigatePagesVertically: ((NavigationDirection) -> Void)?
    let singleClick: () -> Void
    let requestRender: (Int) -> Void
    let accessibilityName: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context _: Context) -> ImageCanvasScrollView {
        let scrollView = ImageCanvasScrollView()
        scrollView.resizeWindow = resizeWindow
        scrollView.navigateHorizontally = navigateHorizontally
        scrollView.navigatePagesVertically = navigatePagesVertically

        let imageView = CanvasImageView()
        imageView.singleClick = singleClick
        imageView.setAccessibilityRole(.image)
        scrollView.documentView = imageView
        return scrollView
    }

    func updateNSView(_ scrollView: ImageCanvasScrollView, context: Context) {
        scrollView.resizeWindow = resizeWindow
        scrollView.navigateHorizontally = navigateHorizontally
        scrollView.navigatePagesVertically = navigatePagesVertically
        scrollView.magnificationChanged = { magnification in
            requestRender(ImageRenderPolicy.decodeBudget(
                sourcePixelSize: sourcePixelSize,
                magnification: magnification,
                isResolutionIndependent: isResolutionIndependent
            ))
        }
        guard let imageView = scrollView.documentView as? CanvasImageView else { return }
        imageView.singleClick = singleClick
        imageView.displayedImage = image
        imageView.setAccessibilityLabel(accessibilityName)

        let pointSize = ImageDisplayGeometry.naturalPointSize(
            pixelSize: sourcePixelSize,
            backingScale: scrollView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        )
        let safeSize = CGSize(
            width: max(pointSize.width, 1),
            height: max(pointSize.height, 1)
        )
        let presentationChanged = context.coordinator.lastPresentationID != presentationID
        context.coordinator.lastPresentationID = presentationID
        let sizeChanged = imageView.frame.size != safeSize
        if sizeChanged {
            imageView.frame = CGRect(origin: .zero, size: safeSize)
            scrollView.imagePointSize = safeSize
        }
        if sizeChanged || presentationChanged {
            DispatchQueue.main.async { [weak scrollView] in scrollView?.fitImage() }
        }

        if let command, context.coordinator.lastCommandID != command.id {
            context.coordinator.lastCommandID = command.id
            DispatchQueue.main.async { [weak scrollView] in
                guard let scrollView else { return }
                switch command.command {
                case .fit: scrollView.fitImage()
                case .actualSize: scrollView.showActualSize()
                case .zoomIn: scrollView.zoom(by: 1.25)
                case .zoomOut: scrollView.zoom(by: 0.8)
                }
            }
        }
    }

    final class Coordinator {
        var lastCommandID: UUID?
        var lastPresentationID: MediaPresentationID?
    }
}
