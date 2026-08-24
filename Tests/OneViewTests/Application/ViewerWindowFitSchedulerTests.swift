@testable import OneViewApplication
import Testing

@MainActor
struct ViewerWindowFitSchedulerTests {
    @Test func aNewWindowFitReplacesTheUnconsumedOne() async throws {
        let gate = WindowFitTurnGate()
        let scheduler = ViewerWindowFitScheduler(waitForDisplayTurn: gate.wait)
        var accepted: [Int] = []

        scheduler.schedule { accepted.append(1) }
        try await waitUntil { gate.waiterCount == 1 }
        scheduler.schedule { accepted.append(2) }
        try await waitUntil { gate.waiterCount == 2 }
        #expect(accepted.isEmpty)

        gate.releaseAll()
        try await waitUntil { accepted == [2] }
        #expect(accepted == [2])
    }

    @Test func cancellationLeavesNoLateWindowMutation() async throws {
        let gate = WindowFitTurnGate()
        let scheduler = ViewerWindowFitScheduler(waitForDisplayTurn: gate.wait)
        var mutationCount = 0

        scheduler.schedule { mutationCount += 1 }
        try await waitUntil { gate.waiterCount == 1 }
        scheduler.cancel()
        gate.releaseAll()
        await Task.yield()

        #expect(mutationCount == 0)
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while !condition(), clock.now < deadline {
            await Task.yield()
        }
        #expect(condition())
    }
}

@MainActor
private final class WindowFitTurnGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var waiterCount: Int {
        waiters.count
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func releaseAll() {
        let waiters = waiters
        self.waiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}
