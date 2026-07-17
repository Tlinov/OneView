import Foundation

@MainActor
final class ViewerControls: ObservableObject {
    enum Command {
        case fit
        case actualSize
        case zoomIn
        case zoomOut
    }

    struct Event {
        let id = UUID()
        let command: Command
    }

    @Published private(set) var command: Event?

    func perform(_ command: Command) {
        self.command = Event(command: command)
    }
}
