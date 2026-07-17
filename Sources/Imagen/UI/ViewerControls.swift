import Foundation

@MainActor
final class ViewerControls: ObservableObject {
    @Published private(set) var canvasCommand = CanvasCommandRequest(command: .fit)

    var resizeWindow: ((CGFloat) -> Bool)?

    func perform(_ command: CanvasCommand) {
        switch command {
        case .zoomIn:
            resizeOrControlCanvas(command, factor: 1.25)
        case .zoomOut:
            resizeOrControlCanvas(command, factor: 0.8)
        case .fit, .actualSize:
            controlCanvas(command)
        }
    }

    func resizeWindowForMagnification(by factor: CGFloat) -> Bool {
        resizeWindow?(factor) ?? false
    }

    func fitCanvas() {
        controlCanvas(.fit)
    }

    private func resizeOrControlCanvas(_ command: CanvasCommand, factor: CGFloat) {
        if resizeWindowForMagnification(by: factor) {
            fitCanvas()
        } else {
            controlCanvas(command)
        }
    }

    private func controlCanvas(_ command: CanvasCommand) {
        canvasCommand = CanvasCommandRequest(command: command)
    }
}
