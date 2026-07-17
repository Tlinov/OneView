import CoreGraphics

struct WindowFirstMagnification {
    enum Action: Equatable {
        case waiting
        case resizedWindow
        case resizedWindowAndZoomCanvas(CGFloat)
        case zoomCanvas(CGFloat)
    }

    private enum Target {
        case undecided
        case window
        case canvas
    }

    private let minimumEffectiveDelta: CGFloat
    private var target = Target.undecided
    private var accumulatedFactor: CGFloat = 1

    init(minimumEffectiveDelta: CGFloat = 0.002) {
        self.minimumEffectiveDelta = minimumEffectiveDelta
    }

    mutating func begin() {
        target = .undecided
        accumulatedFactor = 1
    }

    mutating func update(
        magnification: CGFloat,
        resizeWindow: (CGFloat) -> WindowZoomResult
    ) -> Action {
        let eventFactor = min(max(1 + magnification, 0.1), 10)
        if target == .canvas {
            return .zoomCanvas(eventFactor)
        }

        accumulatedFactor = min(max(accumulatedFactor * eventFactor, 0.1), 10)
        guard abs(accumulatedFactor - 1) >= minimumEffectiveDelta else {
            return .waiting
        }

        let factor = accumulatedFactor
        let result = resizeWindow(factor)
        guard result.resizedWindow || result.canvasFactor != nil else {
            return .waiting
        }

        accumulatedFactor = 1
        if result.resizedWindow, let canvasFactor = result.canvasFactor {
            target = .canvas
            return .resizedWindowAndZoomCanvas(canvasFactor)
        }
        if result.resizedWindow {
            target = .window
            return .resizedWindow
        }

        target = .canvas
        return .zoomCanvas(result.canvasFactor ?? factor)
    }

    mutating func end() {
        target = .undecided
        accumulatedFactor = 1
    }
}
