import Foundation

/// Separates an accepted presentation mount from the AppKit window-layout
/// transaction it causes. One display turn lets SwiftUI publish the exact
/// mounted surface before NSWindow starts a second geometry/layout pass.
@MainActor
final class ViewerWindowFitScheduler {
    typealias WaitForDisplayTurn = @MainActor () async -> Void

    static let displayTurnDelay = Duration.milliseconds(16)

    private let waitForDisplayTurn: WaitForDisplayTurn
    private var revision: UInt64 = 0
    private var task: Task<Void, Never>?

    init(waitForDisplayTurn: @escaping WaitForDisplayTurn = {
        try? await Task.sleep(for: displayTurnDelay)
    }) {
        self.waitForDisplayTurn = waitForDisplayTurn
    }

    func schedule(_ operation: @escaping @MainActor () -> Void) {
        revision &+= 1
        let scheduledRevision = revision
        task?.cancel()
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            await waitForDisplayTurn()
            guard !Task.isCancelled, scheduledRevision == revision else { return }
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
