@testable import OneView
import Testing

struct PresentationInstrumentationTests {
    @Test func bridgeCodeBecomesTheStablePrivacySafeDiagnosticIdentity() throws {
        let diagnostic = try #require(PresentationInstrumentation.failureDiagnostic(
            for: TextDocumentBridgeError.failed(code: "operation_unavailable"),
            family: .text,
            phase: .commit,
            recoveryOutcome: .restored
        ))

        #expect(diagnostic == PresentationFailureDiagnostic(
            code: "operation_unavailable",
            family: .text,
            phase: .commit,
            recoveryOutcome: .restored
        ))
    }

    @Test func pathOrSourceTextCannotBecomeAnOSLogFailureCode() throws {
        let privatePayload = "secretdocumentsource"
        let diagnostic = try #require(PresentationInstrumentation.failureDiagnostic(
            for: TextDocumentBridgeError.failed(code: privatePayload),
            family: .text,
            phase: .prepare,
            recoveryOutcome: .candidateRetired
        ))

        #expect(diagnostic.code == "bridge_internal")
        #expect(!diagnostic.code.contains(privatePayload))
    }

    @Test func typedPreparationErrorOmitsItsAssociatedFileMeasurements() throws {
        let diagnostic = try #require(PresentationInstrumentation.failureDiagnostic(
            for: PresentationPreparationError.resourceLimitExceeded(
                actualBytes: 123_456,
                maximumBytes: 100_000
            ),
            family: .svg,
            phase: .prepare,
            recoveryOutcome: .candidateRetired
        ))

        #expect(diagnostic.code == "resource_limit_exceeded")
        #expect(!diagnostic.code.contains("123456"))
    }

    @Test func cancellationProducesNoFailureRecord() {
        let diagnostic = PresentationInstrumentation.failureDiagnostic(
            for: CancellationError(),
            family: .text,
            phase: .firstFrame,
            recoveryOutcome: .restored
        )

        #expect(diagnostic == nil)
    }
}
