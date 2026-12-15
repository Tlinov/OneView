import Foundation
@testable import OneView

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
        samplesMilliseconds = samples
        p95Milliseconds = DiagramBenchmarkMath.p95(samples)
    }

    func validate(expectedCount: Int) throws {
        let rebuilt = Self(samplesMilliseconds)
        guard expectedCount > 0,
              samplesMilliseconds.count == expectedCount,
              samplesMilliseconds.allSatisfy({ $0.isFinite && $0 >= 0 }),
              rebuilt.p95Milliseconds == p95Milliseconds
        else {
            throw TextDocumentBenchmarkValidationError.invalidMetric
        }
    }
}

struct TextDocumentBenchmarkBundleSizes: Codable {
    let runtimeEntryBytes: Int64
    let runtimeArtifactsBytes: Int64
    let baseLoadedBytes: Int64
    let jsonIncrementalLoadedBytes: Int64
}

struct TextDocumentBenchmarkReceipt: Codable {
    let identity: ReleasePerformanceReceiptIdentity
    let generatedAt: String
    let operatingSystem: String
    let hardwareModel: String
    let sampleCounts: TextDocumentBenchmarkSampleCounts
    let coldRuntime: TextDocumentBenchmarkMetric
    let warmSwitch: TextDocumentBenchmarkMetric
    let languageCold: TextDocumentBenchmarkMetric
    let languageWarm: TextDocumentBenchmarkMetric
    let input100KB: TextDocumentBenchmarkMetric
    let input1MB: TextDocumentBenchmarkMetric
    let swiftEdits8MiB: TextEditMeasurements
    let warmViewport: TextDocumentBenchmarkMetric
    let peakResidentBytes: UInt64
    let baselineResidentBytes: UInt64
    let bundleSizes: TextDocumentBenchmarkBundleSizes
    let loadedResources: [String]
    let releaseBudgets: TextReleasePerformanceBudget

    func validate() throws {
        try identity.validate()
        guard releaseBudgets == ReleasePerformanceBudgets.shared.manifest.text else {
            throw TextDocumentBenchmarkValidationError.budgetMismatch
        }
        try coldRuntime.validate(expectedCount: sampleCounts.coldRuntime)
        try warmSwitch.validate(expectedCount: sampleCounts.warmSwitch)
        try languageCold.validate(expectedCount: sampleCounts.languageCold)
        try languageWarm.validate(expectedCount: sampleCounts.languageWarm)
        try input100KB.validate(expectedCount: sampleCounts.input)
        try input1MB.validate(expectedCount: sampleCounts.input)
        try swiftEdits8MiB.validate(limit: releaseBudgets.eightMiBEditP95Milliseconds)
        try warmViewport.validate(expectedCount: sampleCounts.viewport)
        guard coldRuntime.p95Milliseconds <= releaseBudgets.coldP95Milliseconds else {
            throw TextDocumentBenchmarkValidationError.cold(coldRuntime.p95Milliseconds)
        }
        guard warmSwitch.p95Milliseconds <= releaseBudgets.warmSwitchP95Milliseconds else {
            throw TextDocumentBenchmarkValidationError.warmSwitch(warmSwitch.p95Milliseconds)
        }
        guard input100KB.p95Milliseconds <= releaseBudgets.warmInputP95Milliseconds else {
            throw TextDocumentBenchmarkValidationError.warmInput(input100KB.p95Milliseconds)
        }
        guard input1MB.p95Milliseconds <= releaseBudgets.oneMiBInputP95Milliseconds else {
            throw TextDocumentBenchmarkValidationError.oneMiBInput(input1MB.p95Milliseconds)
        }
        guard warmViewport.p95Milliseconds <= releaseBudgets.warmViewportP95Milliseconds else {
            throw TextDocumentBenchmarkValidationError.viewport(warmViewport.p95Milliseconds)
        }
        guard baselineResidentBytes > 0,
              peakResidentBytes >= baselineResidentBytes,
              bundleSizes.runtimeEntryBytes > 0,
              bundleSizes.runtimeArtifactsBytes >= bundleSizes.runtimeEntryBytes,
              bundleSizes.baseLoadedBytes >= bundleSizes.runtimeEntryBytes,
              bundleSizes.jsonIncrementalLoadedBytes > 0,
              !loadedResources.isEmpty
        else {
            throw TextDocumentBenchmarkValidationError.invalidEvidence
        }
    }

    func write(to url: URL) throws {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

enum TextDocumentBenchmarkValidationError: Error, Equatable {
    case budgetMismatch
    case invalidMetric
    case invalidEvidence
    case cold(Double)
    case warmSwitch(Double)
    case warmInput(Double)
    case oneMiBInput(Double)
    case eightMiBEdit(Double)
    case viewport(Double)
}
