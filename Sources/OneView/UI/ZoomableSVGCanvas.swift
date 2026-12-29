import AppKit
import SwiftUI

/// Adapts window, zoom and gesture decisions to the controller's SVG surface.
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
        let coordinator = context.coordinator
        let changed = coordinator.update(
            scrollView, canvas: presentation.canvasView,
            sessionID: presentationID.presentationSessionID,
            didMount: presentationDidMount
        ) { changed in
            update(scrollView, coordinator: coordinator, presentationChanged: changed)
        }
        if changed {
            presentation.revealFullDetail()
        }
    }

    package static func dismantleNSView(_ scrollView: ImageCanvasScrollView, coordinator: Coordinator) {
        coordinator.invalidateMount()
        scrollView.endDocumentInteraction()
    }

    private func makeScrollView() -> ImageCanvasScrollView {
        let scrollView = ImageCanvasScrollView()
        configure(scrollView)
        scrollView.documentView = presentation.canvasView
        return scrollView
    }

    private func update(
        _ scrollView: ImageCanvasScrollView,
        coordinator: Coordinator,
        presentationChanged: Bool
    ) {
        configure(scrollView)
        scrollView.replaceSVGDocument(presentation.canvasView)

        let inputSurface = presentation.canvasView.inputSurface
        inputSurface.singleClick = coordinator.whileMounted(in: scrollView, perform: singleClick)
        inputSurface.assetURL = presentation.fileURL
        inputSurface.setAccessibilityLabel(accessibilityName)

        let sourceGeometry = presentation.source.sourceGeometry
        let pointSize = sourceGeometry.naturalPointSize(
            backingScale: scrollView.window?.backingScaleFactor
                ?? NSScreen.main?.backingScaleFactor
                ?? 1
        )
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
            coordinator.lastCommandID = command?.id
        }

        if let command, coordinator.lastCommandID != command.id {
            coordinator.lastCommandID = command.id
            let perform = coordinator.whileMounted(in: scrollView) { [weak scrollView] in
                scrollView?.perform(command.command)
            }
            DispatchQueue.main.async { perform() }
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

    @MainActor
    package final class Coordinator {
        var lastCommandID: UUID?
        private var sessionID: UUID?
        private weak var canvas: NSView?
        private var receipt: PresentationMountReceipt?

        init(lastCommandID: UUID?) {
            self.lastCommandID = lastCommandID
        }

        func invalidateMount() {
            receipt = nil
            sessionID = nil
            canvas = nil
        }

        func whileMounted(in scrollView: ImageCanvasScrollView, perform: @escaping () -> Void) -> () -> Void {
            { [weak self, weak scrollView, weak receipt, weak canvas] in
                guard let self, let receipt, self.receipt === receipt, let canvas,
                      scrollView?.documentView === canvas else { return }
                perform()
            }
        }

        func update(
            _ scrollView: ImageCanvasScrollView, canvas: NSView, sessionID: UUID,
            didMount: @escaping () -> Void, operation: (Bool) -> Void
        ) -> Bool {
            if self.sessionID == sessionID, self.canvas === canvas {
                operation(false)
                return false
            }
            let receipt = PresentationMountReceipt()
            self.receipt = receipt
            self.sessionID = sessionID
            self.canvas = canvas
            receipt.update { operation(true) }
            // Install the view now. Publishing the handoff must wait until
            // SwiftUI has finished updating this hierarchy.
            DispatchQueue.main.async { [weak self, weak scrollView, weak canvas] in
                guard let self, self.receipt === receipt, self.sessionID == sessionID else { return }
                guard let scrollView, let canvas, scrollView.documentView === canvas,
                      canvas.superview === scrollView.contentView
                else {
                    invalidateMount()
                    return
                }
                didMount()
            }
            return true
        }
    }
}
