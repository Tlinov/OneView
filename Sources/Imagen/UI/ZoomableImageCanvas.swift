import AppKit
import SwiftUI

struct ZoomableImageCanvas: NSViewRepresentable {
    let image: CGImage
    let presentationID: MediaPresentationID
    let sourceGeometry: ImageSourceGeometry
    let command: ViewerControls.Event?
    let resizeWindow: (CGFloat) -> Bool
    let navigateHorizontally: (NavigationDirection) -> Void
    let navigatePagesVertically: ((NavigationDirection) -> Void)?
    let singleClick: () -> Void
    let requestRender: (Int) -> Void
    let accessibilityName: String

    func makeCoordinator() -> Coordinator {
        Coordinator(lastCommandID: command?.id)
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
        scrollView.backingScaleChanged = { [weak scrollView] backingScale in
            scrollView?.updateImagePointSize(
                sourceGeometry.naturalPointSize(backingScale: backingScale)
            )
            requestRender(ImageRenderPolicy.decodeBudget(
                sourceGeometry: sourceGeometry,
                magnification: scrollView?.magnification ?? 1,
                backingScale: backingScale
            ))
        }
        scrollView.magnificationChanged = { [weak scrollView] magnification in
            requestRender(ImageRenderPolicy.decodeBudget(
                sourceGeometry: sourceGeometry,
                magnification: magnification,
                backingScale: scrollView?.window?.backingScaleFactor
                    ?? NSScreen.main?.backingScaleFactor
                    ?? 1
            ))
        }
        guard let imageView = scrollView.documentView as? CanvasImageView else { return }
        imageView.singleClick = singleClick
        imageView.displayedImage = image
        imageView.assetURL = presentationID.assetID
        imageView.setAccessibilityLabel(accessibilityName)

        let pointSize = sourceGeometry.naturalPointSize(
            backingScale: scrollView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        )
        let presentationChanged = context.coordinator.lastPresentationID != presentationID
        context.coordinator.lastPresentationID = presentationID
        let sizeChanged = imageView.frame.size != pointSize
        scrollView.updateImagePointSize(pointSize)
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

        init(lastCommandID: UUID?) {
            self.lastCommandID = lastCommandID
        }
    }
}
