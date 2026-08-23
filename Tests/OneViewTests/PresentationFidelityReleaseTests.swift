import Foundation
import Testing

@Suite(.enabled(if: ProcessInfo.processInfo.environment["ONEVIEW_FIDELITY_RECEIPT"] == "1"))
struct PresentationFidelityReleaseTests {
    @Test func writesReceiptOnlyForACompletePassingExecutionLedger() throws {
        let environment = ProcessInfo.processInfo.environment
        let corpus = try PresentationFidelityCorpus.load()
        let ledgerURL = try #require(environment["ONEVIEW_FIDELITY_LEDGER"])
        let outputURL = environment["ONEVIEW_FIDELITY_OUTPUT"]
            ?? FileManager.default.currentDirectoryPath +
            "/Build/Benchmarks/presentation-fidelity-latest.json"
        let ledger = try PresentationFidelityExecutionLedger.read(
            from: URL(fileURLWithPath: ledgerURL)
        )
        let receipt = try PresentationFidelityReceipt(
            corpus: corpus,
            ledger: ledger,
            environment: .init(
                generatedAt: ISO8601DateFormatter().string(from: Date()),
                hardwareModel: BenchmarkEnvironmentProbe.hardwareModel,
                operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString
            )
        )
        try receipt.write(to: URL(fileURLWithPath: outputURL), corpus: corpus)
    }
}
