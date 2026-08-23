import AppKit
import SwiftUI

/// Adapts the shared OneView window, zoom, and gesture decisions to the one
/// WebKit surface owned by `SVGPresentationController`.
struct ZoomableSVGCanvas: NSViewRepresentable {
    @ObservedObject var presentation: SVGPresentationController
    let presentationID: MediaPresentationID
    let command: ViewerControls.Event?
    let windowScaler: ViewerWindowScaler
    let fitWindow: (MediaPresentationID, ImageSourceGeometry) -> CGSize?
    let navigateHorizontally: (NavigationDirection) -> Void
    var canNavigateHorizontally: (NavigationDirection) -> Bool = { _ in true }
    let horizontalNavigationEnabled: Bool
    let singleClick: () -> Void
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

        let inputSurface = presentation.canvasView.inputSurface
        inputSurface.singleClick = singleClick
        inputSurface.assetURL = presentation.fileURL
        inputSurface.setAccessibilityLabel(accessibilityName)

        let sourceGeometry = presentation.source.sourceGeometry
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
        scrollView.navigatePagesVertically = nil
        scrollView.canNavigatePagesVertically = { _ in false }
        scrollView.horizontalNavigationEnabled = horizontalNavigationEnabled
        scrollView.verticalPageNavigationEnabled = false
        scrollView.backingScaleChanged = { [weak scrollView] backingScale in
            scrollView?.updateImagePointSize(
                presentation.source.sourceGeometry.naturalPointSize(backingScale: backingScale)
            )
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
