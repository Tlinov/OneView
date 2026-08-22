import AppKit
import SwiftUI

struct ZoomableSystemPreviewCanvas: NSViewRepresentable {
    let presentation: SystemPreviewController
    let presentationID: MediaPresentationID
    let command: ViewerControls.Event?
    let resizeWindow: (CGFloat) -> CGSize?
    let fitWindow: (MediaPresentationID, ImageSourceGeometry) -> CGSize?
    let navigateHorizontally: (NavigationDirection) -> Void
    let canNavigateHorizontally: (NavigationDirection) -> Bool
    let horizontalNavigationEnabled: Bool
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
        presentation.canvasView.setAccessibilityLabel(accessibilityName)
        let geometry = presentation.sourceGeometry
        let pointSize = geometry.naturalPointSize(
            backingScale: scrollView.window?.backingScaleFactor
                ?? NSScreen.main?.backingScaleFactor
                ?? 1
        )
        let presentationChanged = context.coordinator.lastPresentationSessionID
            != presentationID.presentationSessionID
        context.coordinator.lastPresentationSessionID = presentationID.presentationSessionID
        scrollView.updateImagePointSize(pointSize)
        if presentationChanged {
            let viewport = fitWindow(presentationID, geometry)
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
                presentation.sourceGeometry.naturalPointSize(backingScale: backingScale)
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
