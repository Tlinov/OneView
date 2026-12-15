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

    @Test func swiftEditBoundIsInclusiveAndUnroundedAtEveryPosition() throws {
        try fixture(edit: 4).validate()
        #expect(throws: TextDocumentBenchmarkValidationError.eightMiBEdit(4.001)) {
            try fixture(edit: 4.001).validate()
        }
        #expect(throws: TextDocumentBenchmarkValidationError.invalidMetric) {
            try fixture(editCount: 199).validate()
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
        edit: Double = 1,
        editCount: Int = ReleasePerformanceBudgets.shared.manifest.interaction.minimumEvents,
        baseline: UInt64 = 100
    ) throws -> TextDocumentBenchmarkReceipt {
        let identity = try ReleasePerformanceReceiptIdentity.current(
            corpusHash: BenchmarkCorpusIdentity.hash(["text"])
        )
        let metric = TextDocumentBenchmarkMetric([1])
        let identityFirstCount = ReleasePerformanceBudgets.shared.manifest.nativePresentation.samplesPerFamily
        let edits = TextDocumentBenchmarkMetric(Array(repeating: 1, count: editCount))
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
            swiftEdits8MiB: .init(
                first: .init(Array(repeating: 1, count: identityFirstCount)),
                start: edits,
                middle: .init(Array(repeating: edit, count: editCount)),
                end: edits
            ),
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
