import Foundation
@testable import OneView
import Testing

struct NativePresentationBenchmarkReceiptTests {
    @Test func nearestRankP95KeepsTheSlowWarmSampleVisible() {
        let metric = NativePresentationBenchmarkMetric([8, 9, 10, 11, 42])

        #expect(metric.samplesMilliseconds == [8, 9, 10, 11, 42])
        #expect(metric.p95Milliseconds == 42)
        #expect(metric.maximumMilliseconds == 42)
    }

    @Test func everyNativeFamilyMustMeetTheSameWarmFrameContract() throws {
        let passing = try receipt(samples: Array(repeating: 10, count: 20))
        try passing.validate()

        var metrics = passing.warmFirstFrame
        metrics[NativePresentationFamily.svg.rawValue] = NativePresentationBenchmarkMetric(
            Array(repeating: 10, count: 18) + [101, 101]
        )
        let failing = NativePresentationBenchmarkReceipt(
            identity: passing.identity,
            environment: passing.environment,
            warmFirstFrame: metrics,
            budgets: passing.budgets
        )

        #expect(throws: NativePresentationBenchmarkError.self) {
            try failing.validate()
        }

        let tooFew = try receipt(samples: Array(repeating: 10, count: 19))
        #expect(throws: NativePresentationBenchmarkError.self) {
            try tooFew.validate()
        }
    }

    private func receipt(samples: [Double]) throws -> NativePresentationBenchmarkReceipt {
        try NativePresentationBenchmarkReceipt(
            identity: ReleasePerformanceReceiptIdentity.current(
                corpusHash: BenchmarkCorpusIdentity.hash(["native"])
            ),
            environment: NativePresentationBenchmarkEnvironment(
                generatedAt: "fixture",
                hardwareModel: "fixture",
                operatingSystem: "fixture"
            ),
            warmFirstFrame: Dictionary(
                uniqueKeysWithValues: NativePresentationFamily.allCases.map {
                    ($0.rawValue, NativePresentationBenchmarkMetric(samples))
                }
            ),
            budgets: ReleasePerformanceBudgets.shared.manifest.nativePresentation
        )
    }
}
