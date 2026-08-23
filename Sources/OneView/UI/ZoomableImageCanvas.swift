import AppKit
import SwiftUI

struct ZoomableImageCanvas: NSViewRepresentable {
    let image: CGImage
    let presentationID: MediaPresentationID
    let sourceGeometry: ImageSourceGeometry
    let command: ViewerControls.Event?
    let windowScaler: ViewerWindowScaler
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
    var presentationDidMount: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(lastCommandID: command?.id)
    }

    func makeNSView(context _: Context) -> ImageCanvasScrollView {
        PresentationMountMeasurement.make {
            makeScrollView()
        }
    }

    func updateNSView(_ scrollView: ImageCanvasScrollView, context: Context) {
        context.coordinator.mountReceipt.update(onFirstMount: presentationDidMount) {
            update(scrollView, coordinator: context.coordinator)
        }
    }

    private func makeScrollView() -> ImageCanvasScrollView {
        let scrollView = ImageCanvasScrollView()
        scrollView.windowScaler = windowScaler
        scrollView.navigateHorizontally = navigateHorizontally
        scrollView.canNavigateHorizontally = canNavigateHorizontally
        scrollView.navigatePagesVertically = navigatePagesVertically
        scrollView.canNavigatePagesVertically = canNavigatePagesVertically
        scrollView.horizontalNavigationEnabled = horizontalNavigationEnabled
        scrollView.verticalPageNavigationEnabled = verticalPageNavigationEnabled

        let imageView = CanvasImageView()
        imageView.singleClick = singleClick
        imageView.setAccessibilityRole(.image)
        imageView.setAccessibilityIdentifier("viewer.presentation.raster")
        scrollView.documentView = imageView
        return scrollView
    }

    private func update(
        _ scrollView: ImageCanvasScrollView,
        coordinator: Coordinator
    ) {
        scrollView.windowScaler = windowScaler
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
        let assetChanged = coordinator.lastPresentationSessionID
            != presentationID.presentationSessionID
        coordinator.lastPresentationSessionID = presentationID.presentationSessionID
        scrollView.updateImagePointSize(pointSize)
        if assetChanged {
            let viewport = fitWindow(presentationID, sourceGeometry)
            scrollView.fitImage(viewport: viewport)
        }

        if let command, coordinator.lastCommandID != command.id {
            coordinator.lastCommandID = command.id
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
        let mountReceipt = PresentationMountReceipt()

        init(lastCommandID: UUID?) {
            self.lastCommandID = lastCommandID
        }
    }
}
