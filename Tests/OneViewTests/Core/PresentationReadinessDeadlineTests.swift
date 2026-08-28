@testable import OneView
import Testing

@MainActor
struct PresentationReadinessDeadlineTests {
    @Test func oneAbsoluteDeadlineShrinksWithoutRestarting() throws {
        let manualClock = ManualPresentationReadinessClock()
        let deadline = manualClock.clock.deadline(after: .seconds(8))

        #expect(try deadline.remaining() == .seconds(8))
        manualClock.advance(by: .seconds(3))
        #expect(try deadline.remaining() == .seconds(5))
        #expect(try deadline.remaining() == .seconds(5))

        manualClock.advance(by: .seconds(5))
        #expect(throws: PresentationPreparationError.timedOut) {
            _ = try deadline.remaining()
        }
    }

    @Test func svgPolicyCreatesOneBudgetPerSemanticPhase() throws {
        let manualClock = ManualPresentationReadinessClock()
        let policy = SVGReadinessPolicy.production
        let navigation = policy.navigationDeadline(using: manualClock.clock)

        manualClock.advance(by: .seconds(6))
        #expect(try navigation.remaining() == .seconds(2))

        let firstFrame = policy.firstFrameDeadline(using: manualClock.clock)
        #expect(try firstFrame.remaining() == .seconds(2))

        let zoom = policy.zoomDeadline(using: manualClock.clock)
        manualClock.advance(by: .milliseconds(500))
        #expect(try zoom.remaining() == .milliseconds(250))

        let rollback = policy.rollbackDeadline(using: manualClock.clock)
        #expect(try rollback.remaining() == .milliseconds(750))
    }

    @Test func textPolicyUsesShrinkingPrepareInstallAndRollbackBudgets() throws {
        let manualClock = ManualPresentationReadinessClock()
        let policy = TextPresentationReadinessPolicy.production
        let preparation = policy.preparationDeadline(using: manualClock.clock)

        manualClock.advance(by: .seconds(3))
        #expect(
            try preparation.remaining(timedOutAs: TextDocumentBridgeError.timedOut)
                == .seconds(5)
        )

        let firstFrame = policy.firstExactFrameDeadline(using: manualClock.clock)
        manualClock.advance(by: .milliseconds(1250))
        #expect(try firstFrame.remaining() == .milliseconds(750))

        let acknowledgement = policy.acknowledgementDeadline(using: manualClock.clock)
        manualClock.advance(by: .milliseconds(250))
        #expect(
            try acknowledgement.remaining(timedOutAs: TextDocumentBridgeError.timedOut)
                == .milliseconds(500)
        )

        let rollback = policy.rollbackDeadline(using: manualClock.clock)
        #expect(try rollback.remaining() == .milliseconds(750))
    }

    @Test func exhaustedDeadlinePreservesTheOwningDomainTimeout() {
        let manualClock = ManualPresentationReadinessClock()
        let deadline = manualClock.clock.deadline(after: .milliseconds(1))
        manualClock.advance(by: .milliseconds(1))

        #expect(throws: TextDocumentBridgeError.timedOut) {
            _ = try deadline.remaining(timedOutAs: TextDocumentBridgeError.timedOut)
        }
    }

    @Test func viewportPolicyReservesRecoveryInsideOneTerminalBudget() throws {
        let manualClock = ManualPresentationReadinessClock()
        let policy = TextDocumentViewportTimingPolicy(
            forwardTimeout: .milliseconds(2250),
            recoveryTimeout: .milliseconds(750)
        )
        let deadlines = policy.deadlines(using: manualClock.clock)

        #expect(try deadlines.forward.remaining() == .milliseconds(2250))
        #expect(try deadlines.terminal.remaining() == .seconds(3))
        manualClock.advance(by: .milliseconds(2250))
        #expect(throws: PresentationPreparationError.timedOut) {
            _ = try deadlines.forward.remaining()
        }
        #expect(try deadlines.terminal.remaining() == .milliseconds(750))
        manualClock.advance(by: .milliseconds(750))
        #expect(throws: PresentationPreparationError.timedOut) {
            _ = try deadlines.terminal.remaining()
        }
    }

    @Test func viewportPolicyReservesRecoveryWithinAnOuterDeadline() throws {
        let manualClock = ManualPresentationReadinessClock()
        let policy = TextDocumentViewportTimingPolicy(
            forwardTimeout: .milliseconds(2250),
            recoveryTimeout: .milliseconds(750)
        )
        let outerDeadline = manualClock.clock.deadline(after: .seconds(2))
        let deadlines = try policy.deadlines(
            using: manualClock.clock,
            boundedBy: outerDeadline
        )

        #expect(try deadlines.forward.remaining() == .milliseconds(1250))
        #expect(try deadlines.terminal.remaining() == .seconds(2))
        manualClock.advance(by: .milliseconds(1250))
        #expect(throws: PresentationPreparationError.timedOut) {
            _ = try deadlines.forward.remaining()
        }
        #expect(try deadlines.terminal.remaining() == .milliseconds(750))
    }
}

@MainActor
private final class ManualPresentationReadinessClock {
    private var now = ContinuousClock().now

    var clock: PresentationReadinessClock {
        PresentationReadinessClock { [unowned self] in now }
    }

    func advance(by duration: Duration) {
        now = now.advanced(by: duration)
    }
}
