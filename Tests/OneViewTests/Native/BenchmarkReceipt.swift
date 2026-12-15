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
    /// At least 20 timings are needed for nearest-rank p95 to differ from the maximum.
    static let minimumSamples = 20

    let samples: [Double]
    let p95: Double

    init(_ samples: [Double]) {
        self.samples = samples
        p95 = Self.nearestRankP95(self.samples)
    }

    func validate(coldTier: RasterBenchmarkTier? = nil) throws {
        guard !samples.isEmpty,
              samples.allSatisfy({ $0.isFinite && $0 >= 0 }),
              p95 == Self.nearestRankP95(samples)
        else {
            throw BenchmarkValidationError.invalidMetric
        }
        guard samples.count >= Self.minimumSamples else {
            if let coldTier {
                throw BenchmarkValidationError.insufficientColdSamples(tier: coldTier, actual: samples.count)
            }
            throw BenchmarkValidationError.invalidMetric
        }
    }

    private static func nearestRankP95(_ samples: [Double]) -> Double {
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
        let coldLimit = tier == .viewport
            ? rasterBudget.coldP95Milliseconds
            : rasterBudget.detailP95Milliseconds
        let residentLimit = tier == .viewport
            ? rasterBudget.viewportPeakResidentIncreaseBytes
            : rasterBudget.detailPeakResidentIncreaseBytes
        // A fast format cannot compensate for a slow or undersampled neighbor.
        for measurement in measurements {
            try validateMeasurement(measurement, tier: tier, expectedDimension: expectedDimension)
            guard measurement.pipelineCold.p95 <= coldLimit else {
                throw BenchmarkValidationError.cold(tier: tier, milliseconds: measurement.pipelineCold.p95)
            }
            guard measurement.cacheHit.p95 <= rasterBudget.cacheP95Milliseconds else {
                throw BenchmarkValidationError.cache(milliseconds: measurement.cacheHit.p95)
            }
            let peak = measurement.coldResidentMemory.peakIncreaseBytes
            guard peak <= residentLimit else {
                throw BenchmarkValidationError.residentIncrease(tier: tier, bytes: peak)
            }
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
        try measurement.pipelineCold.validate(coldTier: tier)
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
