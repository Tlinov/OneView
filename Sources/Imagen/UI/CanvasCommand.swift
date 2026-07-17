import Foundation

enum CanvasCommand {
    case fit
    case actualSize
    case zoomIn
    case zoomOut
    case zoomBy(CGFloat)
    case fitThenZoom(CGFloat)
}

struct CanvasCommandRequest: Equatable {
    let id = UUID()
    let command: CanvasCommand

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
    }
}
