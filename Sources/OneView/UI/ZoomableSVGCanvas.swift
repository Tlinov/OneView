import AppKit
import SwiftUI

/// Adapts the shared OneView window, zoom, and gesture decisions to the one
/// WebKit surface owned by `SVGPresentationController`.
package struct ZoomableSVGCanvas: NSViewRepresentable {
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

    package init(
        presentation: SVGPresentationController,
        presentationID: MediaPresentationID,
        command: ViewerControls.Event?,
        windowScaler: ViewerWindowScaler,
        fitWindow: @escaping (MediaPresentationID, ImageSourceGeometry) -> CGSize?,
        navigateHorizontally: @escaping (NavigationDirection) -> Void,
        canNavigateHorizontally: @escaping (NavigationDirection) -> Bool = { _ in true },
        horizontalNavigationEnabled: Bool,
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
        self.horizontalNavigationEnabled = horizontalNavigationEnabled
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
        context.coordinator.mountReceipt.update(
            onFirstMount: {
                presentationDidMount()
                presentation.revealFullDetail()
            },
            operation: { update(scrollView, coordinator: context.coordinator) }
        )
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
        if presentationChanged {
            scrollView.resetRotation()
        }
        scrollView.rotationChanged = { [weak scrollView] quarterTurns in
            guard let scrollView else { return }
            let rotatedGeometry = sourceGeometry.rotated(quarterTurns: quarterTurns)
            let viewport = fitWindow(presentationID.rotated(quarterTurns: quarterTurns), rotatedGeometry)
            scrollView.fitImage(viewport: viewport)
        }
        let fittedViewport = presentationChanged
            ? fitWindow(presentationID, sourceGeometry)
            : nil
        if presentationChanged {
            scrollView.setWindowTargetViewport(
                fittedViewport,
                kind: .preparedWindowResize
            )
        }
        scrollView.updateImagePointSize(pointSize)
        if presentationChanged {
            scrollView.fitImage(viewport: fittedViewport)
        }

        if let command, coordinator.lastCommandID != command.id {
            coordinator.lastCommandID = command.id
            DispatchQueue.main.async { [weak scrollView] in
                scrollView?.perform(command.command)
            }
        }
    }

    private func configure(_ scrollView: ImageCanvasScrollView) {
        scrollView.contentScalingMode = .documentResize
        scrollView.windowScaler = windowScaler
        scrollView.singleClick = singleClick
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

    package final class Coordinator {
        var lastCommandID: UUID?
        var lastPresentationSessionID: UUID?
        let mountReceipt = PresentationMountReceipt()

        init(lastCommandID: UUID?) {
            self.lastCommandID = lastCommandID
        }
    }
}
