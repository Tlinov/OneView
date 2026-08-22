import Darwin
import Foundation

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

struct BenchmarkFileManifest: Codable {
    let name: String
    let origin: String
    let bytes: Int64
    let sha256: String
}

struct DecodeBenchmarkMeasurement: Codable {
    let file: String
    let frameIndex: Int
    let frameCount: Int
    let requestedMaxPixelSize: Int
    let sourceWidth: Int
    let sourceHeight: Int
    let rasterWidth: Int
    let rasterHeight: Int
    let rasterBytes: Int
    let pipelineColdMilliseconds: Double
    let cacheHitMilliseconds: Double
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
}

struct FolderBenchmarkMeasurement: Codable {
    let expectedFiles: Int
    let discoveredFiles: Int
    let discoveryMilliseconds: Double
}

struct BenchmarkEnvironment: Codable {
    let generatedAt: String
    let commit: String
    let hardwareModel: String
    let operatingSystem: String
    let processorCount: Int
    let physicalMemoryBytes: UInt64
    let screenDecodeBudget: Int
    let detailDecodeBudget: Int

    static func current(screenDecodeBudget: Int, detailDecodeBudget: Int) -> Self {
        let process = ProcessInfo.processInfo
        return Self(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            commit: process.environment["ONEVIEW_BENCHMARK_COMMIT"] ?? "unknown",
            hardwareModel: BenchmarkEnvironmentProbe.hardwareModel,
            operatingSystem: process.operatingSystemVersionString,
            processorCount: process.processorCount,
            physicalMemoryBytes: process.physicalMemory,
            screenDecodeBudget: screenDecodeBudget,
            detailDecodeBudget: detailDecodeBudget
        )
    }
}

struct BenchmarkReceipt: Codable {
    let environment: BenchmarkEnvironment
    let corpus: [BenchmarkFileManifest]
    let decodes: [DecodeBenchmarkMeasurement]
    let folder: FolderBenchmarkMeasurement

    func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }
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
