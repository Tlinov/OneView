@testable import OneView
import Testing

struct DiagramBenchmarkReceiptTests {
    @Test func releaseThresholdsRejectSlowRendererMeasurements() throws {
        let identity = try ReleasePerformanceReceiptIdentity.current(
            corpusHash: BenchmarkCorpusIdentity.hash(["diagram"])
        )
        let passing = lane(cold: 1199, warm: 99, cache: 99)
        let receipt = DiagramBenchmarkReceipt(
            identity: identity,
            environment: .current(sampleCounts: .init(cold: 1, warm: 1, cacheHit: 1)),
            budgets: ReleasePerformanceBudgets.shared.manifest.diagram,
            bundleSizes: .init(
                officialMermaidBytes: 1,
                beautifulWorkerBytes: 1,
                controllerBytes: 1,
                textRuntimeEntryBytes: 1,
                textRuntimeArtifactsBytes: 1,
                hybridShellBytes: 1
            ),
            officialBaseline: passing,
            hybrid: lane(cold: 1201, warm: 99, cache: 99)
        )

        #expect(throws: DiagramBenchmarkValidationError.cold(
            lane: "fixture",
            milliseconds: 1201
        )) {
            try receipt.validate()
        }
    }

    @Test func receiptRejectsRemoteResourceEvidence() throws {
        let identity = try ReleasePerformanceReceiptIdentity.current(
            corpusHash: BenchmarkCorpusIdentity.hash(["diagram"])
        )
        let local = lane(cold: 1, warm: 1, cache: 1)
        let remote = lane(
            cold: 1,
            warm: 1,
            cache: 1,
            resourceURLs: ["https://example.com/runtime.js"]
        )
        let receipt = DiagramBenchmarkReceipt(
            identity: identity,
            environment: .current(sampleCounts: .init(cold: 1, warm: 1, cacheHit: 1)),
            budgets: ReleasePerformanceBudgets.shared.manifest.diagram,
            bundleSizes: .init(
                officialMermaidBytes: 1,
                beautifulWorkerBytes: 1,
                controllerBytes: 1,
                textRuntimeEntryBytes: 1,
                textRuntimeArtifactsBytes: 1,
                hybridShellBytes: 1
            ),
            officialBaseline: local,
            hybrid: remote
        )

        #expect(throws: DiagramBenchmarkValidationError.remoteResource(lane: "fixture")) {
            try receipt.validate()
        }
    }

    private func lane(
        cold: Double,
        warm: Double,
        cache: Double,
        resourceURLs: [String] = []
    ) -> DiagramRendererLaneBenchmark {
        DiagramRendererLaneBenchmark(
            name: "fixture",
            expectedEngine: "fixture",
            coldRenderMilliseconds: [cold],
            warmRenderMilliseconds: [warm],
            cacheHitMilliseconds: [cache],
            coldP95Milliseconds: cold,
            warmP95Milliseconds: warm,
            cacheHitP95Milliseconds: cache,
            peakResidentBytes: 1,
            shellLoads: 1,
            officialBundleLoads: 1,
            finalCacheEntries: 1,
            finalCacheHits: 1,
            finalCacheMisses: 0,
            resourceURLs: resourceURLs,
            finalEngines: ["fixture"]
        )
    }
}
