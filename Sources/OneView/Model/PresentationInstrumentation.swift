import OSLog

package protocol PresentationDiagnosticCodeProviding: Error {
    var presentationDiagnosticCode: String { get }
}

package enum PresentationFailureFamily: String {
    case raster
    case pdf
    case svg
    case video
    case text
    case systemPreview = "system_preview"
}

package enum PresentationFailurePhase: String {
    case prepare
    case firstFrame = "first_frame"
    case commit
    case recovery
}

package enum PresentationRecoveryOutcome: String {
    case restored
    case candidateRetired = "candidate_retired"
    case terminal
}

package struct PresentationFailureDiagnostic: Equatable {
    package let code: String
    package let family: PresentationFailureFamily
    package let phase: PresentationFailurePhase
    package let recoveryOutcome: PresentationRecoveryOutcome
}

package typealias PresentationFailureReporter = @MainActor (PresentationFailureDiagnostic) -> Void

package enum PresentationInstrumentation {
    private static let logger = Logger(
        subsystem: OneViewApplicationIdentity.bundleIdentifier,
        category: "PointsOfInterest"
    )
    package static let signposter = OSSignposter(logger: logger)

    @MainActor
    package static func recordFailure(_ failure: PresentationFailureDiagnostic) {
        logger.error(
            """
            PresentationFailure code=\(failure.code, privacy: .public) \
            family=\(failure.family.rawValue, privacy: .public) \
            phase=\(failure.phase.rawValue, privacy: .public) \
            recoveryOutcome=\(failure.recoveryOutcome.rawValue, privacy: .public)
            """
        )
    }

    package static func failureDiagnostic(
        for error: Error,
        family: PresentationFailureFamily,
        phase: PresentationFailurePhase,
        recoveryOutcome: PresentationRecoveryOutcome
    ) -> PresentationFailureDiagnostic? {
        guard !(error is CancellationError) else { return nil }
        let suppliedCode = (error as? any PresentationDiagnosticCodeProviding)?
            .presentationDiagnosticCode ?? "unclassified"
        return PresentationFailureDiagnostic(
            code: stableCode(suppliedCode),
            family: family,
            phase: phase,
            recoveryOutcome: recoveryOutcome
        )
    }

    package static func measure<Value>(
        _ name: StaticString,
        operation: () throws -> Value
    ) rethrows -> Value {
        let interval = signposter.beginInterval(name, id: signposter.makeSignpostID())
        defer { signposter.endInterval(name, interval) }
        return try operation()
    }

    package static func measure<Value>(
        _ name: StaticString,
        isolation _: isolated (any Actor)? = #isolation,
        operation: () async throws -> Value
    ) async rethrows -> Value {
        let interval = signposter.beginInterval(name, id: signposter.makeSignpostID())
        defer { signposter.endInterval(name, interval) }
        return try await operation()
    }

    private static func stableCode(_ candidate: String) -> String {
        guard (1 ... 64).contains(candidate.utf8.count),
              candidate.unicodeScalars.allSatisfy({ scalar in
                  switch scalar.value {
                  case 48 ... 57, 95, 97 ... 122:
                      true
                  default:
                      false
                  }
              })
        else { return "unclassified" }
        return candidate
    }
}
