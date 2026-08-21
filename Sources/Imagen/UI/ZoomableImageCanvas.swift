import AppKit
import SwiftUI

struct ZoomableImageCanvas: NSViewRepresentable {
    let image: CGImage
    let presentationID: MediaPresentationID
    let sourceGeometry: ImageSourceGeometry
    let command: ViewerControls.Event?
    let resizeWindow: (CGFloat) -> CGSize?
    let fitWindow: (MediaPresentationID, ImageSourceGeometry) -> CGSize?
    let navigateHorizontally: (NavigationDirection) -> Void
    var canNavigateHorizontally: (NavigationDirection) -> Bool = { _ in true }
    let navigatePagesVertically: ((NavigationDirection) -> Void)?
    var canNavigatePagesVertically: (NavigationDirection) -> Bool = { _ in true }
    let horizontalNavigationEnabled: Bool
    let verticalPageNavigationEnabled: Bool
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
        scrollView.canNavigateHorizontally = canNavigateHorizontally
        scrollView.navigatePagesVertically = navigatePagesVertically
        scrollView.canNavigatePagesVertically = canNavigatePagesVertically
        scrollView.horizontalNavigationEnabled = horizontalNavigationEnabled
        scrollView.verticalPageNavigationEnabled = verticalPageNavigationEnabled

        let imageView = CanvasImageView()
        imageView.singleClick = singleClick
        imageView.setAccessibilityRole(.image)
        scrollView.documentView = imageView
        return scrollView
    }

    func updateNSView(_ scrollView: ImageCanvasScrollView, context: Context) {
        scrollView.resizeWindow = resizeWindow
        scrollView.navigateHorizontally = navigateHorizontally
        scrollView.canNavigateHorizontally = canNavigateHorizontally
        scrollView.navigatePagesVertically = navigatePagesVertically
        scrollView.canNavigatePagesVertically = canNavigatePagesVertically
        scrollView.horizontalNavigationEnabled = horizontalNavigationEnabled
        scrollView.verticalPageNavigationEnabled = verticalPageNavigationEnabled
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
        let assetChanged = context.coordinator.lastPresentationSessionID
            != presentationID.presentationSessionID
        context.coordinator.lastPresentationSessionID = presentationID.presentationSessionID
        scrollView.updateImagePointSize(pointSize)
        if assetChanged {
            let viewport = fitWindow(presentationID, sourceGeometry)
            scrollView.fitImage(viewport: viewport)
        }

        if let command, context.coordinator.lastCommandID != command.id {
            context.coordinator.lastCommandID = command.id
            DispatchQueue.main.async { [weak scrollView] in
                guard let scrollView else { return }
                switch command.command {
                case .fit: scrollView.fitImage()
                case .actualSize: scrollView.showActualSize()
                case .zoomIn, .zoomOut:
                    if let factor = command.command.zoomFactor {
                        scrollView.zoom(by: factor)
                    }
                }
            }
        }
    }

    final class Coordinator {
        var lastCommandID: UUID?
        var lastPresentationSessionID: UUID?

        init(lastCommandID: UUID?) {
            self.lastCommandID = lastCommandID
        }
    }
}
