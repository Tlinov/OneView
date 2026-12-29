import AppKit
import SwiftUI

package struct ZoomableImageCanvas: NSViewRepresentable {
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

    package init(
        image: CGImage,
        presentationID: MediaPresentationID,
        sourceGeometry: ImageSourceGeometry,
        command: ViewerControls.Event?,
        windowScaler: ViewerWindowScaler,
        fitWindow: @escaping (MediaPresentationID, ImageSourceGeometry) -> CGSize?,
        navigateHorizontally: @escaping (NavigationDirection) -> Void,
        canNavigateHorizontally: @escaping (NavigationDirection) -> Bool = { _ in true },
        navigatePagesVertically: ((NavigationDirection) -> Void)?,
        canNavigatePagesVertically: @escaping (NavigationDirection) -> Bool = { _ in true },
        horizontalNavigationEnabled: Bool,
        verticalPageNavigationEnabled: Bool,
        singleClick: @escaping () -> Void,
        requestRender: @escaping (Int) -> Void,
        accessibilityName: String,
        presentationDidMount: @escaping () -> Void = {}
    ) {
        self.image = image
        self.presentationID = presentationID
        self.sourceGeometry = sourceGeometry
        self.command = command
        self.windowScaler = windowScaler
        self.fitWindow = fitWindow
        self.navigateHorizontally = navigateHorizontally
        self.canNavigateHorizontally = canNavigateHorizontally
        self.navigatePagesVertically = navigatePagesVertically
        self.canNavigatePagesVertically = canNavigatePagesVertically
        self.horizontalNavigationEnabled = horizontalNavigationEnabled
        self.verticalPageNavigationEnabled = verticalPageNavigationEnabled
        self.singleClick = singleClick
        self.requestRender = requestRender
        self.accessibilityName = accessibilityName
        self.presentationDidMount = presentationDidMount
    }

    package func makeCoordinator() -> Coordinator {
        Coordinator(lastCommandID: command?.id)
    }

    package func makeNSView(context _: Context) -> ImageCanvasScrollView {
        PresentationMountMeasurement.make {
            makeScrollView()
        }
    }

    package func updateNSView(_ scrollView: ImageCanvasScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.mountReceipt.update {
            update(scrollView, coordinator: coordinator)
        }
        // SwiftUI keeps the same scroll view while paging through a TIFF.
        // Measure its first update once, acknowledge each new owner after installation.
        if coordinator.lastMountedID != presentationID {
            coordinator.lastMountedID = presentationID
            presentationDidMount()
        }
    }

    private func makeScrollView() -> ImageCanvasScrollView {
        let scrollView = ImageCanvasScrollView()
        scrollView.windowScaler = windowScaler
        scrollView.singleClick = singleClick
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
        scrollView.singleClick = singleClick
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
        if assetChanged {
            scrollView.resetRotation()
        }
        scrollView.rotationChanged = { [weak scrollView] quarterTurns in
            guard let scrollView else { return }
            let rotatedGeometry = sourceGeometry.rotated(quarterTurns: quarterTurns)
            let viewport = fitWindow(presentationID.rotated(quarterTurns: quarterTurns), rotatedGeometry)
            scrollView.fitImage(viewport: viewport)
        }
        scrollView.updateImagePointSize(pointSize)
        if assetChanged {
            let viewport = fitWindow(presentationID, sourceGeometry)
            scrollView.fitImage(viewport: viewport)
        }

        if let command, coordinator.lastCommandID != command.id {
            coordinator.lastCommandID = command.id
            DispatchQueue.main.async { [weak scrollView] in
                scrollView?.perform(command.command)
            }
        }
    }

    package final class Coordinator {
        var lastCommandID: UUID?
        var lastPresentationSessionID: UUID?
        var lastMountedID: MediaPresentationID?
        let mountReceipt = PresentationMountReceipt()

        init(lastCommandID: UUID?) {
            self.lastCommandID = lastCommandID
        }
    }
}
