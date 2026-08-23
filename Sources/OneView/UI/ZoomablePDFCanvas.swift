import AppKit
import SwiftUI

package struct ZoomablePDFCanvas: NSViewRepresentable {
    @ObservedObject var presentation: PDFPresentationController
    let presentationID: MediaPresentationID
    let command: ViewerControls.Event?
    let windowScaler: ViewerWindowScaler
    let fitWindow: (MediaPresentationID, ImageSourceGeometry) -> CGSize?
    let navigateHorizontally: (NavigationDirection) -> Void
    let canNavigateHorizontally: (NavigationDirection) -> Bool
    let navigatePagesVertically: (NavigationDirection) -> Void
    let canNavigatePagesVertically: (NavigationDirection) -> Bool
    let horizontalNavigationEnabled: Bool
    let verticalPageNavigationEnabled: Bool
    let singleClick: () -> Void
    let accessibilityName: String
    var presentationDidMount: () -> Void = {}

    package init(
        presentation: PDFPresentationController,
        presentationID: MediaPresentationID,
        command: ViewerControls.Event?,
        windowScaler: ViewerWindowScaler,
        fitWindow: @escaping (MediaPresentationID, ImageSourceGeometry) -> CGSize?,
        navigateHorizontally: @escaping (NavigationDirection) -> Void,
        canNavigateHorizontally: @escaping (NavigationDirection) -> Bool,
        navigatePagesVertically: @escaping (NavigationDirection) -> Void,
        canNavigatePagesVertically: @escaping (NavigationDirection) -> Bool,
        horizontalNavigationEnabled: Bool,
        verticalPageNavigationEnabled: Bool,
        singleClick: @escaping () -> Void,
        accessibilityName: String,
        presentationDidMount: @escaping () -> Void = {}
    ) {
        self.presentation = presentation
        self.presentationID = presentationID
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
        context.coordinator.mountReceipt.update(onFirstMount: presentationDidMount) {
            update(scrollView, coordinator: context.coordinator)
        }
    }

    private func makeScrollView() -> ImageCanvasScrollView {
        let scrollView = ImageCanvasScrollView()
        configure(scrollView)
        scrollView.documentView = presentation.canvasView
        return scrollView
    }

    private func update(
        _ scrollView: ImageCanvasScrollView,
        coordinator: Coordinator
    ) {
        configure(scrollView)
        if scrollView.documentView !== presentation.canvasView {
            scrollView.documentView = presentation.canvasView
        }
        presentation.canvasView.singleClick = singleClick
        presentation.canvasView.setAccessibilityLabel(accessibilityName)

        let sourceGeometry = presentation.sourceGeometry
        let pointSize = sourceGeometry.naturalPointSize(
            backingScale: scrollView.window?.backingScaleFactor
                ?? NSScreen.main?.backingScaleFactor
                ?? 1
        )
        let presentationChanged = coordinator.lastPresentationSessionID
            != presentationID.presentationSessionID
        coordinator.lastPresentationSessionID = presentationID.presentationSessionID
        scrollView.updateImagePointSize(pointSize)
        if presentationChanged {
            let viewport = fitWindow(presentationID, sourceGeometry)
            scrollView.fitImage(viewport: viewport)
        }

        if let command, coordinator.lastCommandID != command.id {
            coordinator.lastCommandID = command.id
            DispatchQueue.main.async { [weak scrollView] in
                guard let scrollView else { return }
                switch command.command {
                case .fit:
                    scrollView.fitImage()
                case .actualSize:
                    scrollView.showActualSize()
                case .zoomIn, .zoomOut:
                    if let factor = command.command.zoomFactor {
                        scrollView.zoom(by: factor)
                    }
                }
            }
        }
    }

    private func configure(_ scrollView: ImageCanvasScrollView) {
        scrollView.contentScalingMode = .documentResize
        scrollView.windowScaler = windowScaler
        scrollView.navigateHorizontally = navigateHorizontally
        scrollView.canNavigateHorizontally = canNavigateHorizontally
        scrollView.navigatePagesVertically = navigatePagesVertically
        scrollView.canNavigatePagesVertically = canNavigatePagesVertically
        scrollView.horizontalNavigationEnabled = horizontalNavigationEnabled
        scrollView.verticalPageNavigationEnabled = verticalPageNavigationEnabled
        scrollView.backingScaleChanged = { [weak scrollView] backingScale in
            scrollView?.updateImagePointSize(
                presentation.sourceGeometry.naturalPointSize(backingScale: backingScale)
            )
        }
    }

    package final class Coordinator {
        var lastCommandID: UUID?
        var lastPresentationSessionID: UUID?
        let mountReceipt = PresentationMountReceipt()

        init(lastCommandID: UUID?) {
            self.lastCommandID = lastCommandID
        }
    }
}
