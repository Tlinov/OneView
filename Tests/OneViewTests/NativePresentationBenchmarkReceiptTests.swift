import Foundation
import Testing

struct NativePresentationBenchmarkReceiptTests {
    @Test func nearestRankP95KeepsTheSlowWarmSampleVisible() {
        let metric = NativePresentationBenchmarkMetric([8, 9, 10, 11, 42])

        #expect(metric.samplesMilliseconds == [8, 9, 10, 11, 42])
        #expect(metric.p95Milliseconds == 42)
        #expect(metric.maximumMilliseconds == 42)
    }

    @Test func everyNativeFamilyMustMeetTheSameWarmFrameContract() throws {
        let passing = receipt(samples: [10, 11, 12])
        try passing.validate()

        var metrics = passing.warmFirstFrame
        metrics[NativePresentationFamily.svg.rawValue] = NativePresentationBenchmarkMetric([10, 11, 101])
        let failing = NativePresentationBenchmarkReceipt(
            environment: passing.environment,
            warmFirstFrame: metrics,
            budgets: passing.budgets
        )

        #expect(throws: NativePresentationBenchmarkError.self) {
            try failing.validate()
        }
    }

    private func receipt(samples: [Double]) -> NativePresentationBenchmarkReceipt {
        NativePresentationBenchmarkReceipt(
            environment: NativePresentationBenchmarkEnvironment(
                generatedAt: "fixture",
                commit: "fixture",
                hardwareModel: "fixture",
                operatingSystem: "fixture"
            ),
            warmFirstFrame: Dictionary(
                uniqueKeysWithValues: NativePresentationFamily.allCases.map {
                    ($0.rawValue, NativePresentationBenchmarkMetric(samples))
                }
            ),
            budgets: NativePresentationBenchmarkBudgets(
                expectedSamplesPerFamily: samples.count,
                warmFirstFrameP95Milliseconds: 100
            )
        )
    }
}
