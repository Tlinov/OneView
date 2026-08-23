import Darwin
import Foundation
@testable import OneView

struct DiagramBenchmarkEnvironment: Codable {
    let generatedAt: String
    let hardwareModel: String
    let operatingSystem: String
    let processorCount: Int
    let physicalMemoryBytes: UInt64
    let rssMeasurementScope: String
    let sampleCounts: DiagramBenchmarkSampleCounts
}

struct DiagramBenchmarkSampleCounts: Codable {
    let cold: Int
    let warm: Int
    let cacheHit: Int
}

struct DiagramBenchmarkBundleSizes: Codable {
    let officialMermaidBytes: Int64
    let beautifulWorkerBytes: Int64
    let controllerBytes: Int64
    let textRuntimeEntryBytes: Int64
    let textRuntimeArtifactsBytes: Int64
    let hybridShellBytes: Int64

    var hybridControllerAndRuntimeEntryBytes: Int64 {
        controllerBytes + textRuntimeEntryBytes
    }
}

struct DiagramBenchmarkReceipt: Codable {
    let identity: ReleasePerformanceReceiptIdentity
    let environment: DiagramBenchmarkEnvironment
    let budgets: DiagramReleasePerformanceBudget
    let bundleSizes: DiagramBenchmarkBundleSizes
    let officialBaseline: DiagramRendererLaneBenchmark
    let hybrid: DiagramRendererLaneBenchmark

    func validate() throws {
        try identity.validate()
        guard budgets == ReleasePerformanceBudgets.shared.manifest.diagram else {
            throw DiagramBenchmarkValidationError.budgetMismatch
        }
        try validate(officialBaseline)
        try validate(hybrid)
    }

    func write(to url: URL) throws {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }

    private func validate(_ lane: DiagramRendererLaneBenchmark) throws {
        guard lane.coldRenderMilliseconds.count == environment.sampleCounts.cold,
              lane.warmRenderMilliseconds.count == environment.sampleCounts.warm,
              lane.cacheHitMilliseconds.count == environment.sampleCounts.cacheHit,
              lane.coldRenderMilliseconds.allSatisfy({ $0.isFinite && $0 >= 0 }),
              lane.warmRenderMilliseconds.allSatisfy({ $0.isFinite && $0 >= 0 }),
              lane.cacheHitMilliseconds.allSatisfy({ $0.isFinite && $0 >= 0 }),
              lane.coldP95Milliseconds
              == DiagramBenchmarkMath.roundedMilliseconds(
                  DiagramBenchmarkMath.p95(lane.coldRenderMilliseconds)
              ),
              lane.warmP95Milliseconds
              == DiagramBenchmarkMath.roundedMilliseconds(
                  DiagramBenchmarkMath.p95(lane.warmRenderMilliseconds)
              ),
              lane.cacheHitP95Milliseconds
              == DiagramBenchmarkMath.roundedMilliseconds(
                  DiagramBenchmarkMath.p95(lane.cacheHitMilliseconds)
              )
        else {
            throw DiagramBenchmarkValidationError.invalidMetric(lane: lane.name)
        }
        guard !lane.finalEngines.isEmpty,
              lane.finalEngines.allSatisfy({ $0 == lane.expectedEngine })
        else {
            throw DiagramBenchmarkValidationError.engine(lane: lane.name)
        }
        guard lane.resourceURLs.allSatisfy({ value in
            let lowercased = value.lowercased()
            return !lowercased.hasPrefix("http://") && !lowercased.hasPrefix("https://")
        }) else {
            throw DiagramBenchmarkValidationError.remoteResource(lane: lane.name)
        }
        guard lane.coldP95Milliseconds <= budgets.coldP95Milliseconds else {
            throw DiagramBenchmarkValidationError.cold(
                lane: lane.name,
                milliseconds: lane.coldP95Milliseconds
            )
        }
        guard lane.warmP95Milliseconds <= budgets.warmP95Milliseconds else {
            throw DiagramBenchmarkValidationError.warm(
                lane: lane.name,
                milliseconds: lane.warmP95Milliseconds
            )
        }
        guard lane.cacheHitP95Milliseconds <= budgets.cacheP95Milliseconds else {
            throw DiagramBenchmarkValidationError.cache(
                lane: lane.name,
                milliseconds: lane.cacheHitP95Milliseconds
            )
        }
    }
}

enum DiagramBenchmarkValidationError: Error, Equatable {
    case budgetMismatch
    case invalidMetric(lane: String)
    case engine(lane: String)
    case remoteResource(lane: String)
    case cold(lane: String, milliseconds: Double)
    case warm(lane: String, milliseconds: Double)
    case cache(lane: String, milliseconds: Double)
}

struct DiagramRendererLaneBenchmark: Codable {
    let name: String
    let expectedEngine: String
    let coldRenderMilliseconds: [Double]
    let warmRenderMilliseconds: [Double]
    let cacheHitMilliseconds: [Double]
    let coldP95Milliseconds: Double
    let warmP95Milliseconds: Double
    let cacheHitP95Milliseconds: Double
    let peakResidentBytes: UInt64
    let shellLoads: Int
    let officialBundleLoads: Int
    let finalCacheEntries: Int
    let finalCacheHits: Int
    let finalCacheMisses: Int
    let resourceURLs: [String]
    let finalEngines: [String]
}

extension DiagramRendererLaneBenchmark {
    func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    static func read(from url: URL) throws -> Self {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}

enum DiagramBenchmarkMath {
    static func p95(_ samples: [Double]) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sorted = samples.sorted()
        let index = max(0, min(sorted.count - 1, Int(ceil(Double(sorted.count) * 0.95)) - 1))
        return sorted[index]
    }

    static func roundedMilliseconds(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    static func roundedMilliseconds(_ values: [Double]) -> [Double] {
        values.map(roundedMilliseconds)
    }
}

enum DiagramBenchmarkProcessMemory {
    static var currentProcessResidentBytes: UInt64 {
        residentBytes(processID: getpid())
    }

    static func residentBytes(processID: pid_t) -> UInt64 {
        guard processID > 0 else { return 0 }
        var info = proc_taskinfo()
        let expectedSize = Int32(MemoryLayout<proc_taskinfo>.size)
        let actualSize = withUnsafeMutablePointer(to: &info) { pointer in
            proc_pidinfo(processID, PROC_PIDTASKINFO, 0, pointer, expectedSize)
        }
        return actualSize == expectedSize ? info.pti_resident_size : 0
    }
}

extension DiagramBenchmarkEnvironment {
    static func current(sampleCounts: DiagramBenchmarkSampleCounts) -> Self {
        let process = ProcessInfo.processInfo
        return Self(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            hardwareModel: BenchmarkEnvironmentProbe.hardwareModel,
            operatingSystem: process.operatingSystemVersionString,
            processorCount: process.processorCount,
            physicalMemoryBytes: process.physicalMemory,
            rssMeasurementScope: "one isolated xctest process per lane plus its active WKWebView WebContent " +
                "process, sampled after every render",
            sampleCounts: sampleCounts
        )
    }
}
