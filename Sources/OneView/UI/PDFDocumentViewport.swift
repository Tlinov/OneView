import AppKit
import SwiftUI

package struct PDFDocumentViewport: NSViewRepresentable {
    @ObservedObject var presentation: PDFPresentationController
    let presentationID: MediaPresentationID
    let command: ViewerControls.Event?
    let windowScaler: ViewerWindowScaler
    let fitWindow: (MediaPresentationID, ImageSourceGeometry) -> CGSize?
    let navigateHorizontally: (NavigationDirection) -> Void
    let canNavigateHorizontally: (NavigationDirection) -> Bool
    let horizontalNavigationEnabled: Bool
    let accessibilityName: String
    var presentationDidMount: () -> Void

    package init(
        presentation: PDFPresentationController,
        presentationID: MediaPresentationID,
        command: ViewerControls.Event? = nil,
        windowScaler: ViewerWindowScaler = .inert,
        fitWindow: @escaping (MediaPresentationID, ImageSourceGeometry) -> CGSize? = { _, _ in nil },
        navigateHorizontally: @escaping (NavigationDirection) -> Void = { _ in },
        canNavigateHorizontally: @escaping (NavigationDirection) -> Bool = { _ in false },
        horizontalNavigationEnabled: Bool = true,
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
        self.accessibilityName = accessibilityName
        self.presentationDidMount = presentationDidMount
    }

    package func makeCoordinator() -> Coordinator {
        Coordinator(lastCommandID: command?.id)
    }

    package func makeNSView(context _: Context) -> NSView {
        PresentationMountMeasurement.make { presentation.canvasView }
    }

    package func updateNSView(_: NSView, context: Context) {
        let didMount = { DispatchQueue.main.async { presentationDidMount() } }
        context.coordinator.mountReceipt.update(onFirstMount: didMount) {
            presentation.windowScaler = windowScaler
            let view = presentation.canvasView.pdfView
            view.navigateHorizontally = navigateHorizontally
            view.canNavigateHorizontally = canNavigateHorizontally
            view.horizontalNavigationEnabled = horizontalNavigationEnabled
            view.setAccessibilityLabel(accessibilityName)
            let needsFit = context.coordinator.sessionID != presentationID.presentationSessionID
                || context.coordinator.lastSourceGeometry != presentation.sourceGeometry
            if needsFit {
                context.coordinator.sessionID = presentationID.presentationSessionID
                context.coordinator.lastSourceGeometry = presentation.sourceGeometry
                _ = fitWindow(presentationID, presentation.sourceGeometry)
            }
            if let command, context.coordinator.lastCommandID != command.id {
                context.coordinator.lastCommandID = command.id
                DispatchQueue.main.async { [weak presentation] in
                    guard let presentation, presentation.isActive else { return }
                    switch command.command {
                    case .fit: presentation.fitPage()
                    case .actualSize: presentation.showActualSize()
                    case .zoomIn, .zoomOut:
                        if let factor = command.command.zoomFactor { presentation.zoom(by: factor) }
                    case .rotateLeft: presentation.rotateLeft()
                    case .rotateRight: presentation.rotateRight()
                    }
                }
            }
        }
    }

    package final class Coordinator {
        var lastCommandID: UUID?
        var sessionID: UUID?
        var lastSourceGeometry: ImageSourceGeometry?
        let mountReceipt = PresentationMountReceipt()
        init(lastCommandID: UUID?) {
            self.lastCommandID = lastCommandID
        }
    }
}
