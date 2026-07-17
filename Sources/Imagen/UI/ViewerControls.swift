import Foundation

@MainActor
final class ViewerControls: ObservableObject {
    @Published private(set) var canvasCommand = CanvasCommandRequest(command: .fit)

    var resizeWindow: ((CGFloat) -> Bool)?

    func perform(_ command: CanvasCommand) {
        controlCanvas(command)
    }

    func resizeWindowForMagnification(by factor: CGFloat) -> Bool {
        resizeWindow?(factor) ?? false
    }

    func fitCanvas() {
        controlCanvas(.fit)
    }

    private func controlCanvas(_ command: CanvasCommand) {
        canvasCommand = CanvasCommandRequest(command: command)
    }
}
