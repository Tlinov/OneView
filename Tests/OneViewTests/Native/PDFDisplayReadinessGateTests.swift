@testable import OneView
import Testing

@MainActor
struct PDFDisplayReadinessGateTests {
    @Test func timeoutIsOneShotAndALateDisplayCannotRewriteItsOutcome() async throws {
        let gate = PDFDisplayReadinessGate()
        let clock = ContinuousClock()
        let started = clock.now

        let outcome = await outcome {
            try await gate.wait(for: 1, timeout: .milliseconds(20))
        }

        #expect(outcome == .timedOut)
        #expect(started.duration(to: clock.now) < .milliseconds(200))
        gate.acceptDisplay(revision: 1)
        try await gate.wait(for: 1, timeout: .milliseconds(20))
        #expect(outcome == .timedOut)
    }

    @Test func cancellationIsOneShotAndALateDisplayOnlyServesFutureWaiters() async throws {
        let gate = PDFDisplayReadinessGate()
        let task = Task { @MainActor in
            await outcome {
                try await gate.wait(for: 2, timeout: .seconds(2))
            }
        }
        await Task.yield()

        task.cancel()
        #expect(await task.value == .cancelled)

        gate.acceptDisplay(revision: 2)
        try await gate.wait(for: 2, timeout: .milliseconds(20))
    }

    @Test func cancellationBeforeWaiterRegistrationReturnsImmediately() async {
        let gate = PDFDisplayReadinessGate()
        let clock = ContinuousClock()
        let started = clock.now
        let task = Task { @MainActor in
            await outcome {
                try await gate.wait(for: 1, timeout: .seconds(2))
            }
        }
        task.cancel()

        #expect(await task.value == .cancelled)
        #expect(started.duration(to: clock.now) < .milliseconds(200))
    }

    @Test func aDisplayRevisionOnlyCompletesMatchingOrOlderWaiters() async throws {
        let gate = PDFDisplayReadinessGate()
        var firstFinished = false
        var secondFinished = false
        let first = Task { @MainActor in
            try await gate.wait(for: 3, timeout: .seconds(1))
            firstFinished = true
        }
        let second = Task { @MainActor in
            try await gate.wait(for: 4, timeout: .seconds(1))
            secondFinished = true
        }
        await Task.yield()

        gate.acceptDisplay(revision: 3)
        try await first.value
        #expect(firstFinished)
        #expect(!secondFinished)

        gate.acceptDisplay(revision: 4)
        try await second.value
        #expect(secondFinished)
    }

    private func outcome(
        _ operation: @MainActor () async throws -> Void
    ) async -> PDFDisplayReadinessOutcome {
        do {
            try await operation()
            return .displayed
        } catch is CancellationError {
            return .cancelled
        } catch PresentationPreparationError.timedOut {
            return .timedOut
        } catch {
            return .unexpected
        }
    }
}

private enum PDFDisplayReadinessOutcome: Equatable {
    case displayed
    case cancelled
    case timedOut
    case unexpected
}
