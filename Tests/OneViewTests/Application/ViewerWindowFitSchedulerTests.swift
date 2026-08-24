@testable import OneViewApplication
import Testing

@MainActor
struct ViewerWindowFitSchedulerTests {
    @Test func aNewWindowFitReplacesTheUnconsumedOne() async throws {
        let scheduler = ViewerWindowFitScheduler(delay: .milliseconds(20))
        var accepted: [Int] = []

        scheduler.schedule { accepted.append(1) }
        scheduler.schedule { accepted.append(2) }
        #expect(accepted.isEmpty)

        try await Task.sleep(for: .milliseconds(50))
        #expect(accepted == [2])
    }

    @Test func cancellationLeavesNoLateWindowMutation() async throws {
        let scheduler = ViewerWindowFitScheduler(delay: .milliseconds(20))
        var mutationCount = 0

        scheduler.schedule { mutationCount += 1 }
        scheduler.cancel()

        try await Task.sleep(for: .milliseconds(50))
        #expect(mutationCount == 0)
    }
}
