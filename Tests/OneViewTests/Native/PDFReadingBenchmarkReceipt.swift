import Foundation
@testable import OneView

struct PDFReadingBenchmarkReceipt: Codable {
    static let corpusPages = [2, 20, 50]

    let identity: ReleasePerformanceReceiptIdentity
    let operatingSystem: String
    let framesPerSecond: Int
    let corpusPageCounts: [Int]
    let corpusBytes: [Int]
    let cold: NativePresentationBenchmarkMetric
    let renderedResponse: NativePresentationBenchmarkMetric
    let anchorErrorsPhysicalPixels: [Double]

    var responseP99Milliseconds: Double {
        let samples = renderedResponse.samplesMilliseconds.sorted()
        guard !samples.isEmpty else { return .infinity }
        return samples[Int(ceil(Double(samples.count) * 0.99)) - 1]
    }

    enum Failure: Error, Equatable {
        case invalidCorpus
        case invalidSamples
        case cold(Double)
        case response(p95: Double, p99: Double)
        case anchor(Double)
    }

    func validate() throws {
        try identity.validate()
        try cold.validate()
        try renderedResponse.validate()
        let budgets = ReleasePerformanceBudgets.shared.manifest
        let events = renderedResponse.samplesMilliseconds.count
        guard corpusPageCounts == Self.corpusPages,
              corpusPageCounts.allSatisfy({ $0 <= budgets.pdf.ordinaryMaximumPages }),
              corpusBytes.count == corpusPageCounts.count,
              corpusBytes.allSatisfy({ $0 > 0 && $0 <= budgets.pdf.ordinaryMaximumSourceBytes })
        else { throw Failure.invalidCorpus }

        // Two zoom events followed by two scroll events. Only zoom has a fixed anchor.
        let zoomCount = events / 4 * 2 + min(events % 4, 2)
        guard framesPerSecond > 0, !operatingSystem.isEmpty,
              cold.samplesMilliseconds.count == budgets.pdf.coldSamples,
              events >= budgets.interaction.minimumEvents,
              anchorErrorsPhysicalPixels.count == zoomCount,
              anchorErrorsPhysicalPixels.allSatisfy({ $0.isFinite && $0 >= 0 }),
              let error = anchorErrorsPhysicalPixels.max()
        else { throw Failure.invalidSamples }
        guard cold.p95Milliseconds <= budgets.pdf.coldP95Milliseconds else {
            throw Failure.cold(cold.p95Milliseconds)
        }
        let period = 1000 / Double(framesPerSecond)
        let p95 = renderedResponse.p95Milliseconds
        let p99 = responseP99Milliseconds
        guard p95 <= period * budgets.interaction.responseP95DisplayPeriods,
              p99 <= period * budgets.interaction.responseP99DisplayPeriods
        else { throw Failure.response(p95: p95, p99: p99) }
        guard error <= budgets.interaction.maximumAnchorErrorPhysicalPixels else { throw Failure.anchor(error) }
    }
}
