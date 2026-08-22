import Foundation

struct TextDocumentBenchmarkSampleCounts: Codable {
    let coldRuntime: Int
    let warmSwitch: Int
    let languageCold: Int
    let languageWarm: Int
    let input: Int
    let viewport: Int
}

struct TextDocumentBenchmarkMetric: Codable {
    let samplesMilliseconds: [Double]
    let p95Milliseconds: Double

    init(_ samples: [Double]) {
        samplesMilliseconds = DiagramBenchmarkMath.roundedMilliseconds(samples)
        p95Milliseconds = DiagramBenchmarkMath.roundedMilliseconds(
            DiagramBenchmarkMath.p95(samples)
        )
    }
}

struct TextDocumentBenchmarkBundleSizes: Codable {
    let runtimeEntryBytes: Int64
    let runtimeArtifactsBytes: Int64
    let baseLoadedBytes: Int64
    let jsonIncrementalLoadedBytes: Int64
}

struct TextDocumentBenchmarkBudgets: Codable {
    let input100KBP95Milliseconds: Double
    let input1MBP95Milliseconds: Double
    let mainRuntimeBytes: Int64
    let oneLanguageBytes: Int64
    let rssRegressionRatio: Double
    let warmViewportP95Milliseconds: Double
}

struct TextDocumentBenchmarkReceipt: Codable {
    let generatedAt: String
    let commit: String
    let operatingSystem: String
    let hardwareModel: String
    let sampleCounts: TextDocumentBenchmarkSampleCounts
    let coldRuntime: TextDocumentBenchmarkMetric
    let warmSwitch: TextDocumentBenchmarkMetric
    let languageCold: TextDocumentBenchmarkMetric
    let languageWarm: TextDocumentBenchmarkMetric
    let input100KB: TextDocumentBenchmarkMetric
    let input1MB: TextDocumentBenchmarkMetric
    let warmViewport: TextDocumentBenchmarkMetric
    let peakResidentBytes: UInt64
    let baselinePeakResidentBytes: UInt64?
    let bundleSizes: TextDocumentBenchmarkBundleSizes
    let loadedResources: [String]
    let budgets: TextDocumentBenchmarkBudgets

    func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
