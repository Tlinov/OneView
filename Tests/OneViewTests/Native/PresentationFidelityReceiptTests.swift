import Foundation
@testable import OneView
import Testing

struct PresentationFidelityReceiptTests {
    @Test func receiptRequiresEveryExecutedSelectorAndCurrentCorpusIdentity() throws {
        let corpus = try PresentationFidelityCorpus.load()
        let ledger = try validLedger(corpus: corpus)
        let receipt = try PresentationFidelityReceipt(
            corpus: corpus,
            ledger: ledger,
            environment: .init(
                generatedAt: "fixture",
                hardwareModel: "fixture",
                operatingSystem: "fixture"
            )
        )

        try receipt.validate(corpus: corpus)
        #expect(receipt.axisKeys == corpus.axisKeys)
        #expect(receipt.executions.map(\.selector) == corpus.evidenceSelectors)
    }

    @Test func failedOrMissingEvidenceCannotBecomeAReceipt() throws {
        let corpus = try PresentationFidelityCorpus.load()
        let valid = try validLedger(corpus: corpus)
        let missing = PresentationFidelityExecutionLedger(
            schemaVersion: valid.schemaVersion,
            corpusHash: valid.corpusHash,
            commit: valid.commit,
            executions: Array(valid.executions.dropLast())
        )
        #expect(throws: PresentationFidelityReceiptError.selectorSet) {
            _ = try PresentationFidelityReceipt(
                corpus: corpus,
                ledger: missing,
                environment: .init(
                    generatedAt: "fixture",
                    hardwareModel: "fixture",
                    operatingSystem: "fixture"
                )
            )
        }

        var failedExecutions = valid.executions
        let first = failedExecutions[0]
        failedExecutions[0] = PresentationFidelityExecution(
            selector: first.selector,
            discoveredTests: first.discoveredTests,
            durationMilliseconds: first.durationMilliseconds,
            outputSHA256: first.outputSHA256,
            result: "failed"
        )
        let failed = PresentationFidelityExecutionLedger(
            schemaVersion: valid.schemaVersion,
            corpusHash: valid.corpusHash,
            commit: valid.commit,
            executions: failedExecutions
        )
        #expect(throws: PresentationFidelityReceiptError.invalidExecution(first.selector)) {
            _ = try PresentationFidelityReceipt(
                corpus: corpus,
                ledger: failed,
                environment: .init(
                    generatedAt: "fixture",
                    hardwareModel: "fixture",
                    operatingSystem: "fixture"
                )
            )
        }
    }

    private func validLedger(
        corpus: PresentationFidelityCorpus
    ) throws -> PresentationFidelityExecutionLedger {
        try PresentationFidelityExecutionLedger(
            schemaVersion: 1,
            corpusHash: corpus.contentHash,
            commit: BenchmarkSourceRevision.current,
            executions: corpus.evidenceSelectors.map {
                PresentationFidelityExecution(
                    selector: $0,
                    discoveredTests: 1,
                    durationMilliseconds: 1,
                    outputSHA256: String(repeating: "a", count: 64),
                    result: "passed"
                )
            }
        )
    }
}
