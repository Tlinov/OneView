extension TextDocumentPresentationSurface {
    func onRuntimeFailure(_ handler: @escaping @MainActor (Error) -> Void) {
        coordinator.onRuntimeFailure { [weak self] error in
            self?.reportFailure(error, phase: .recovery, recoveryOutcome: .terminal)
            self?.terminalRuntimeFailureWasReported = true
            handler(error)
        }
    }

    func resolvePreparationFailure(
        _ preparationError: Error,
        candidate: TextDocumentBridgeCandidate,
        installed: Bool,
        protectsCommittedFrame: Bool,
        phase: PresentationFailurePhase
    ) async -> Error {
        do {
            try await restoreAfterFailedPreparation(candidate, installed: installed)
        } catch {
            reportFailure(
                preparationError is CancellationError ? error : preparationError,
                phase: preparationError is CancellationError ? .recovery : phase,
                recoveryOutcome: .terminal
            )
            retireCover()
            return TextDocumentBridgeError.failed(code: "rollback_failed")
        }
        reportFailure(
            preparationError,
            phase: phase,
            recoveryOutcome: protectsCommittedFrame ? .restored : .candidateRetired
        )
        return preparationError
    }

    func resolveCommitFailure(
        _ commitError: Error,
        candidate: TextDocumentBridgeCandidate
    ) async -> Error {
        do {
            try await rollbackCandidate(candidate)
        } catch {
            reportFailure(
                commitError is CancellationError ? error : commitError,
                phase: commitError is CancellationError ? .recovery : .commit,
                recoveryOutcome: .terminal
            )
            return TextDocumentBridgeError.failed(code: "rollback_failed")
        }
        reportFailure(commitError, phase: .commit, recoveryOutcome: .restored)
        return commitError
    }

    private func reportFailure(
        _ error: Error,
        phase: PresentationFailurePhase,
        recoveryOutcome: PresentationRecoveryOutcome
    ) {
        guard !terminalRuntimeFailureWasReported else { return }
        guard let diagnostic = PresentationInstrumentation.failureDiagnostic(
            for: error,
            family: .text,
            phase: phase,
            recoveryOutcome: recoveryOutcome
        ) else { return }
        failureReporter(diagnostic)
    }
}
