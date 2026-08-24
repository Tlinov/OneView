@testable import OneView
import Testing

struct TextDocumentBenchmarkReceiptTests {
    @Test func releaseThresholdsValidateRealMetricsInsteadOfOnlyRecordingThem() throws {
        var receipt = try fixture()
        try receipt.validate()

        receipt = try fixture(cold: 1501)
        #expect(throws: TextDocumentBenchmarkValidationError.cold(1501)) {
            try receipt.validate()
        }
    }

    @Test func receiptRejectsMissingBaselineEvidence() throws {
        let receipt = try fixture(baseline: 0)

        #expect(throws: TextDocumentBenchmarkValidationError.invalidEvidence) {
            try receipt.validate()
        }
    }

    private func fixture(
        cold: Double = 1499,
        baseline: UInt64 = 100
    ) throws -> TextDocumentBenchmarkReceipt {
        let identity = try ReleasePerformanceReceiptIdentity.current(
            corpusHash: BenchmarkCorpusIdentity.hash(["text"])
        )
        let metric = TextDocumentBenchmarkMetric([1])
        return TextDocumentBenchmarkReceipt(
            identity: identity,
            generatedAt: "2026-08-23T00:00:00Z",
            operatingSystem: "macOS",
            hardwareModel: "fixture",
            sampleCounts: .init(
                coldRuntime: 1,
                warmSwitch: 1,
                languageCold: 1,
                languageWarm: 1,
                input: 1,
                viewport: 1
            ),
            coldRuntime: .init([cold]),
            warmSwitch: metric,
            languageCold: metric,
            languageWarm: metric,
            input100KB: metric,
            input1MB: metric,
            warmViewport: metric,
            peakResidentBytes: 100,
            baselineResidentBytes: baseline,
            bundleSizes: .init(
                runtimeEntryBytes: 1,
                runtimeArtifactsBytes: 1,
                baseLoadedBytes: 1,
                jsonIncrementalLoadedBytes: 1
            ),
            loadedResources: ["runtime.js"],
            releaseBudgets: ReleasePerformanceBudgets.shared.manifest.text
        )
    }
}
