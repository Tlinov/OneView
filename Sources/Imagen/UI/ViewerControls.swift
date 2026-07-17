import Foundation

@MainActor
final class ViewerControls: ObservableObject {
    @Published private(set) var canvasCommand = CanvasCommandRequest(command: .fit)

    var resizeWindow: ((CGFloat) -> WindowZoomResult)?

    func perform(_ command: CanvasCommand) {
        switch command {
        case .zoomIn:
            resizeOrControlCanvas(command, factor: 1.25)
        case .zoomOut:
            resizeOrControlCanvas(command, factor: 0.8)
        case .fit, .actualSize, .zoomBy, .fitThenZoom:
            controlCanvas(command)
        }
    }

    func resizeWindowForMagnification(by factor: CGFloat) -> WindowZoomResult {
        resizeWindow?(factor) ?? WindowZoomResult(
            resizedWindow: false,
            canvasFactor: factor
        )
    }

    func fitCanvas() {
        controlCanvas(.fit)
    }

    private func resizeOrControlCanvas(_ command: CanvasCommand, factor: CGFloat) {
        let result = resizeWindowForMagnification(by: factor)
        if result.resizedWindow, let canvasFactor = result.canvasFactor {
            controlCanvas(.fitThenZoom(canvasFactor))
        } else if result.resizedWindow {
            fitCanvas()
        } else {
            controlCanvas(result.canvasFactor.map(CanvasCommand.zoomBy) ?? command)
        }
    }

    private func controlCanvas(_ command: CanvasCommand) {
        canvasCommand = CanvasCommandRequest(command: command)
    }
}
