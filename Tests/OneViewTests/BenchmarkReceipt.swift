import Darwin
import Foundation
@testable import OneView

enum BenchmarkEnvironmentProbe {
    static var hardwareModel: String {
        var length = 0
        guard sysctlbyname("hw.model", nil, &length, nil, 0) == 0 else { return "unknown" }
        var bytes = [CChar](repeating: 0, count: length)
        guard sysctlbyname("hw.model", &bytes, &length, nil, 0) == 0 else { return "unknown" }
        return String(
            bytes: bytes.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) },
            encoding: .utf8
        ) ?? "unknown"
    }
}

struct BenchmarkFileManifest: Codable, Equatable {
    let name: String
    let origin: String
    let bytes: Int64
    let sha256: String
}

enum RasterBenchmarkTier: String, Codable, Equatable {
    case viewport
    case detail
}

struct BenchmarkMillisecondsMetric: Codable, Equatable {
    let samples: [Double]
    let p95: Double

    init(_ samples: [Double]) {
        self.samples = samples.map { ($0 * 100).rounded() / 100 }
        p95 = Self.nearestRankP95(self.samples)
    }

    func validate() throws {
        guard !samples.isEmpty,
              samples.allSatisfy({ $0.isFinite && $0 >= 0 }),
              p95 == Self.nearestRankP95(samples)
        else {
            throw BenchmarkValidationError.invalidMetric
        }
    }

    static func nearestRankP95(_ samples: [Double]) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sorted = samples.sorted()
        let index = max(Int(ceil(Double(sorted.count) * 0.95)) - 1, 0)
        return sorted[index]
    }
}

struct DecodeBenchmarkMeasurement: Codable, Equatable {
    let file: String
    let tier: RasterBenchmarkTier
    let frameIndex: Int
    let frameCount: Int
    let requestedMaxPixelSize: Int
    let effectiveMaxPixelSize: Int
    let sourceWidth: Int
    let sourceHeight: Int
    let rasterWidth: Int
    let rasterHeight: Int
    let rasterBytes: Int
    let pipelineCold: BenchmarkMillisecondsMetric
    let cacheHit: BenchmarkMillisecondsMetric
    let coldResidentMemory: BenchmarkResidentMemory
}

struct BenchmarkResidentMemory: Codable, Equatable {
    let baselineResidentBytes: UInt64
    let peakResidentBytes: UInt64
    let peakIncreaseBytes: UInt64

    init(baselineResidentBytes: UInt64, observedPeakResidentBytes: UInt64) {
        self.baselineResidentBytes = baselineResidentBytes
        peakResidentBytes = max(baselineResidentBytes, observedPeakResidentBytes)
        peakIncreaseBytes = peakResidentBytes - baselineResidentBytes
    }

    func validate() throws {
        guard baselineResidentBytes > 0,
              peakResidentBytes >= baselineResidentBytes,
              peakIncreaseBytes == peakResidentBytes - baselineResidentBytes
        else { throw BenchmarkValidationError.invalidResidentMemory }
    }
}

struct FolderBenchmarkMeasurement: Codable, Equatable {
    let expectedFiles: Int
    let discoveredFiles: Int
    let discovery: BenchmarkMillisecondsMetric
}

struct BenchmarkEnvironment: Codable, Equatable {
    let generatedAt: String
    let hardwareModel: String
    let operatingSystem: String
    let processorCount: Int
    let physicalMemoryBytes: UInt64

    static func current() -> Self {
        let process = ProcessInfo.processInfo
        return Self(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            hardwareModel: BenchmarkEnvironmentProbe.hardwareModel,
            operatingSystem: process.operatingSystemVersionString,
            processorCount: process.processorCount,
            physicalMemoryBytes: process.physicalMemory
        )
    }
}

struct BenchmarkReceipt: Codable, Equatable {
    let identity: ReleasePerformanceReceiptIdentity
    let environment: BenchmarkEnvironment
    let rasterBudget: RasterReleasePerformanceBudget
    let folderBudget: FolderReleasePerformanceBudget
    let corpus: [BenchmarkFileManifest]
    let decodes: [DecodeBenchmarkMeasurement]
    let folder: FolderBenchmarkMeasurement

    func validate() throws {
        try identity.validate()
        let approved = ReleasePerformanceBudgets.shared.manifest
        guard rasterBudget == approved.raster, folderBudget == approved.folder else {
            throw BenchmarkValidationError.budgetMismatch
        }
        guard !corpus.isEmpty,
              corpus.allSatisfy({
                  $0.bytes > 0
                      && $0.sha256.count == 64
                      && $0.sha256.allSatisfy(\.isHexDigit)
              })
        else {
            throw BenchmarkValidationError.invalidCorpus
        }
        guard folder.expectedFiles == folderBudget.fileCount,
              folder.discoveredFiles == folderBudget.fileCount
        else {
            throw BenchmarkValidationError.folderCount(
                expected: folderBudget.fileCount,
                actual: folder.discoveredFiles
            )
        }
        try folder.discovery.validate()
        guard folder.discovery.p95 <= folderBudget.discoveryP95Milliseconds else {
            throw BenchmarkValidationError.folder(milliseconds: folder.discovery.p95)
        }
        try validate(.viewport, expectedDimension: rasterBudget.viewportPixelDimension)
        try validate(.detail, expectedDimension: rasterBudget.detailPixelDimension)
        let cacheSamples = decodes.flatMap(\.cacheHit.samples)
        let cacheP95 = BenchmarkMillisecondsMetric.nearestRankP95(cacheSamples)
        guard cacheP95 <= rasterBudget.cacheP95Milliseconds else {
            throw BenchmarkValidationError.cache(milliseconds: cacheP95)
        }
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

    private func validate(
        _ tier: RasterBenchmarkTier,
        expectedDimension: Int
    ) throws {
        let measurements = decodes.filter { $0.tier == tier }
        guard !measurements.isEmpty else {
            throw BenchmarkValidationError.missingTier(tier)
        }
        for measurement in measurements {
            try validateMeasurement(measurement, tier: tier, expectedDimension: expectedDimension)
        }
        let coldSamples = measurements.flatMap(\.pipelineCold.samples)
        guard coldSamples.count >= 20 else {
            throw BenchmarkValidationError.insufficientColdSamples(
                tier: tier,
                actual: coldSamples.count
            )
        }
        let coldP95 = BenchmarkMillisecondsMetric.nearestRankP95(coldSamples)
        let coldLimit = tier == .viewport
            ? rasterBudget.coldP95Milliseconds
            : rasterBudget.detailP95Milliseconds
        guard coldP95 <= coldLimit else {
            throw BenchmarkValidationError.cold(tier: tier, milliseconds: coldP95)
        }
        let peakResidentIncrease = measurements
            .map(\.coldResidentMemory.peakIncreaseBytes)
            .max() ?? 0
        let residentLimit = tier == .viewport
            ? rasterBudget.viewportPeakResidentIncreaseBytes
            : rasterBudget.detailPeakResidentIncreaseBytes
        guard peakResidentIncrease <= residentLimit else {
            throw BenchmarkValidationError.residentIncrease(
                tier: tier,
                bytes: peakResidentIncrease
            )
        }
    }

    private func validateMeasurement(
        _ measurement: DecodeBenchmarkMeasurement,
        tier: RasterBenchmarkTier,
        expectedDimension: Int
    ) throws {
        guard measurement.requestedMaxPixelSize == expectedDimension else {
            throw BenchmarkValidationError.dimension(
                tier: tier,
                expected: expectedDimension,
                actual: measurement.requestedMaxPixelSize
            )
        }
        guard measurement.sourceWidth > 0, measurement.sourceHeight > 0,
              measurement.rasterWidth > 0, measurement.rasterHeight > 0,
              measurement.rasterBytes > 0
        else {
            throw BenchmarkValidationError.invalidRaster(measurement.file)
        }
        let naturalTarget = min(
            measurement.requestedMaxPixelSize,
            max(measurement.sourceWidth, measurement.sourceHeight)
        )
        let decodedEdge = max(measurement.rasterWidth, measurement.rasterHeight)
        guard measurement.effectiveMaxPixelSize == decodedEdge else {
            throw BenchmarkValidationError.effectiveDimension(
                tier: tier,
                expected: decodedEdge,
                actual: measurement.effectiveMaxPixelSize
            )
        }
        guard (1 ... naturalTarget).contains(decodedEdge) else {
            throw BenchmarkValidationError.rasterDimension(
                tier: tier,
                maximum: naturalTarget,
                actual: decodedEdge
            )
        }
        try measurement.pipelineCold.validate()
        try measurement.cacheHit.validate()
        try measurement.coldResidentMemory.validate()
    }
}

enum BenchmarkValidationError: Error, Equatable {
    case budgetMismatch
    case invalidCorpus
    case invalidMetric
    case invalidRaster(String)
    case missingTier(RasterBenchmarkTier)
    case dimension(tier: RasterBenchmarkTier, expected: Int, actual: Int)
    case effectiveDimension(tier: RasterBenchmarkTier, expected: Int, actual: Int)
    case rasterDimension(tier: RasterBenchmarkTier, maximum: Int, actual: Int)
    case invalidResidentMemory
    case insufficientColdSamples(tier: RasterBenchmarkTier, actual: Int)
    case cold(tier: RasterBenchmarkTier, milliseconds: Double)
    case cache(milliseconds: Double)
    case residentIncrease(tier: RasterBenchmarkTier, bytes: UInt64)
    case folderCount(expected: Int, actual: Int)
    case folder(milliseconds: Double)
}

enum BenchmarkProcessMemory {
    static var currentResidentBytes: UInt64 {
        var info = proc_taskinfo()
        let expectedSize = Int32(MemoryLayout<proc_taskinfo>.size)
        let actualSize = proc_pidinfo(
            getpid(),
            PROC_PIDTASKINFO,
            0,
            &info,
            expectedSize
        )
        return actualSize == expectedSize ? info.pti_resident_size : 0
    }

    static func measurePeak<Value>(
        samplingInterval: Duration = .milliseconds(1),
        operation: () async throws -> Value
    ) async throws -> (value: Value, memory: BenchmarkResidentMemory) {
        let sampler = BenchmarkResidentMemorySampler(baseline: currentResidentBytes)
        let samplingTask = Task.detached(priority: .userInitiated) {
            while sampler.sample() {
                try? await Task.sleep(for: samplingInterval)
            }
        }

        do {
            let value = try await operation()
            let memory = sampler.stop()
            samplingTask.cancel()
            _ = await samplingTask.value
            return (value, memory)
        } catch {
            _ = sampler.stop()
            samplingTask.cancel()
            _ = await samplingTask.value
            throw error
        }
    }
}

private final class BenchmarkResidentMemorySampler: @unchecked Sendable {
    private let lock = NSLock()
    private let baseline: UInt64
    private var peak: UInt64
    private var isSampling = true

    init(baseline: UInt64) {
        self.baseline = baseline
        peak = baseline
    }

    func sample() -> Bool {
        let residentBytes = BenchmarkProcessMemory.currentResidentBytes
        return lock.withLock {
            guard isSampling else { return false }
            peak = max(peak, residentBytes)
            return true
        }
    }

    func stop() -> BenchmarkResidentMemory {
        let residentBytes = BenchmarkProcessMemory.currentResidentBytes
        return lock.withLock {
            peak = max(peak, residentBytes)
            isSampling = false
            return BenchmarkResidentMemory(
                baselineResidentBytes: baseline,
                observedPeakResidentBytes: peak
            )
        }
    }
}
