import AppKit
import SwiftUI

/// Adapts the shared Imagen window, zoom, and gesture decisions to the one
/// WebKit surface owned by `SVGPresentationController`.
struct ZoomableSVGCanvas: NSViewRepresentable {
    @ObservedObject var presentation: SVGPresentationController
    let presentationID: MediaPresentationID
    let command: ViewerControls.Event?
    let resizeWindow: (CGFloat) -> CGSize?
    let fitWindow: (MediaPresentationID, ImageSourceGeometry) -> CGSize?
    let navigateHorizontally: (NavigationDirection) -> Void
    var canNavigateHorizontally: (NavigationDirection) -> Bool = { _ in true }
    let horizontalNavigationEnabled: Bool
    let singleClick: () -> Void
    let accessibilityName: String

    func makeCoordinator() -> Coordinator {
        Coordinator(lastCommandID: command?.id)
    }

    func makeNSView(context _: Context) -> ImageCanvasScrollView {
        let scrollView = ImageCanvasScrollView()
        configure(scrollView)
        scrollView.documentView = presentation.canvasView
        return scrollView
    }

    func updateNSView(_ scrollView: ImageCanvasScrollView, context: Context) {
        configure(scrollView)
        if scrollView.documentView !== presentation.canvasView {
            scrollView.documentView = presentation.canvasView
        }

        let inputSurface = presentation.canvasView.inputSurface
        inputSurface.singleClick = singleClick
        inputSurface.assetURL = presentation.document.url
        inputSurface.setAccessibilityLabel(accessibilityName)

        let sourceGeometry = presentation.document.sourceGeometry
        let pointSize = sourceGeometry.naturalPointSize(
            backingScale: scrollView.window?.backingScaleFactor
                ?? NSScreen.main?.backingScaleFactor
                ?? 1
        )
        let presentationChanged = context.coordinator.lastPresentationSessionID
            != presentationID.presentationSessionID
        context.coordinator.lastPresentationSessionID = presentationID.presentationSessionID
        scrollView.updateImagePointSize(pointSize)
        if presentationChanged {
            let viewport = fitWindow(presentationID, sourceGeometry)
            scrollView.fitImage(viewport: viewport)
        }

        if let command, context.coordinator.lastCommandID != command.id {
            context.coordinator.lastCommandID = command.id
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
        scrollView.resizeWindow = resizeWindow
        scrollView.navigateHorizontally = navigateHorizontally
        scrollView.canNavigateHorizontally = canNavigateHorizontally
        scrollView.navigatePagesVertically = nil
        scrollView.canNavigatePagesVertically = { _ in false }
        scrollView.horizontalNavigationEnabled = horizontalNavigationEnabled
        scrollView.verticalPageNavigationEnabled = false
        scrollView.backingScaleChanged = { [weak scrollView] backingScale in
            scrollView?.updateImagePointSize(
                presentation.document.sourceGeometry.naturalPointSize(backingScale: backingScale)
            )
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
