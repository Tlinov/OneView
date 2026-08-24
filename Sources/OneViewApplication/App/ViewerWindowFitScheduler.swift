import Foundation

/// Separates an accepted presentation mount from the AppKit window-layout
/// transaction it causes. One display turn lets SwiftUI publish the exact
/// mounted surface before NSWindow starts a second geometry/layout pass.
@MainActor
final class ViewerWindowFitScheduler {
    static let displayTurnDelay = Duration.milliseconds(16)

    private let delay: Duration
    private var revision: UInt64 = 0
    private var task: Task<Void, Never>?

    init(delay: Duration = displayTurnDelay) {
        self.delay = delay
    }

    func schedule(_ operation: @escaping @MainActor () -> Void) {
        revision &+= 1
        let scheduledRevision = revision
        task?.cancel()
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: delay)
                try Task.checkCancellation()
            } catch {
                return
            }
            guard scheduledRevision == revision else { return }
            task = nil
            operation()
        }
    }

    func cancel() {
        revision &+= 1
        task?.cancel()
        task = nil
    }
}
