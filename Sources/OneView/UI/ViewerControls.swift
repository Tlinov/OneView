import Foundation

@MainActor
package final class ViewerControls: ObservableObject {
    package enum Command: Equatable {
        case fit
        case actualSize
        case zoomIn
        case zoomOut
        case rotateLeft
        case rotateRight

        package var zoomFactor: CGFloat? {
            switch self {
            case .zoomIn: 1.25
            case .zoomOut: 0.8
            case .fit, .actualSize, .rotateLeft, .rotateRight: nil
            }
        }
    }

    package struct Event {
        package let id = UUID()
        package let command: Command

        package init(command: Command) {
            self.command = command
        }
    }

    @Published package private(set) var command: Event?

    package init() {}

    package func perform(_ command: Command) {
        self.command = Event(command: command)
    }
}
