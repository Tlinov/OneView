import Foundation
@testable import OneView
import Testing

@Suite(
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["ONEVIEW_BENCHMARK"] == "1")
)
struct PerformanceBenchmarkTests {
    private let screenDecodeBudget = 3072
    private let detailDecodeBudget = 12000

    @Test func recordsDecodeCacheAndFolderPerformance() async throws {
        let environment = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let output = URL(fileURLWithPath: environment["ONEVIEW_BENCHMARK_OUTPUT"]
            ?? root.appendingPathComponent("Build/Benchmarks/latest.json").path)
        let external = environment["ONEVIEW_BENCHMARK_CORPUS"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        let corpus = try await BenchmarkCorpus(
            workDirectory: output.deletingLastPathComponent().appendingPathComponent("SyntheticCorpus"),
            externalDirectory: external
        )

        var decodes: [DecodeBenchmarkMeasurement] = []
        for media in corpus.media {
            let firstFrame = try await measureFrame(media, frameIndex: 0, maxPixelSize: screenDecodeBudget)
            decodes.append(firstFrame)
            if firstFrame.frameCount > 1 {
                try await decodes.append(measureFrame(
                    media,
                    frameIndex: 1,
                    maxPixelSize: screenDecodeBudget
                ))
            }
            try await decodes.append(measureFrame(
                media,
                frameIndex: 0,
                maxPixelSize: detailDecodeBudget
            ))
        }
        let folder = try await measureFolder(corpus)
        let receipt = BenchmarkReceipt(
            environment: .current(
                screenDecodeBudget: screenDecodeBudget,
                detailDecodeBudget: detailDecodeBudget
            ),
            corpus: corpus.media.map(\.manifest),
            decodes: decodes,
            folder: folder
        )
        try receipt.write(to: output)

        print("OneView benchmark: \(decodes.count) decode paths, \(folder.discoveredFiles) folder files")
        print("Receipt: \(output.path)")
        #expect(folder.discoveredFiles == corpus.folderFileCount)
    }

    private func measureFrame(
        _ media: BenchmarkMedia,
        frameIndex: Int,
        maxPixelSize: Int
    ) async throws -> DecodeBenchmarkMeasurement {
        let cold = try await measureColdDecode(
            media,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        )
        let cacheHitMilliseconds = try await measureCacheHits(
            media,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        )
        let decoded = cold.decoded

        return DecodeBenchmarkMeasurement(
            file: media.url.lastPathComponent,
            frameIndex: frameIndex,
            frameCount: decoded.frameCount,
            requestedMaxPixelSize: maxPixelSize,
            sourceWidth: Int(decoded.sourceGeometry.size.width),
            sourceHeight: Int(decoded.sourceGeometry.size.height),
            rasterWidth: decoded.image.width,
            rasterHeight: decoded.image.height,
            rasterBytes: decoded.image.bytesPerRow * decoded.image.height,
            pipelineColdMilliseconds: cold.milliseconds,
            cacheHitMilliseconds: cacheHitMilliseconds,
            coldResidentMemory: cold.memory
        )
    }

    private func measureColdDecode(
        _ media: BenchmarkMedia,
        frameIndex: Int,
        maxPixelSize: Int
    ) async throws -> ColdDecodeMeasurement {
        var coldSamples: [Double] = []
        var memorySamples: [BenchmarkResidentMemory] = []
        var representative: RasterDecode?
        for _ in 0 ..< 3 {
            representative = nil
            let pipeline = RasterPipeline()
            let measured: (
                value: (value: RasterDecode, milliseconds: Double),
                memory: BenchmarkResidentMemory
            )
            do {
                measured = try await BenchmarkProcessMemory.measurePeak {
                    try await measure {
                        try await pipeline.decode(
                            ImageAsset(url: media.url),
                            frameIndex: frameIndex,
                            maxPixelSize: maxPixelSize
                        )
                    }
                }
            } catch {
                throw BenchmarkError.decodeFailed(
                    file: media.url.lastPathComponent,
                    frameIndex: frameIndex,
                    maxPixelSize: maxPixelSize,
                    cause: String(describing: error)
                )
            }
            representative = measured.value.value
            coldSamples.append(measured.value.milliseconds)
            memorySamples.append(measured.memory)
        }
        guard let decoded = representative,
              let memory = memorySamples.max(by: {
                  $0.peakIncreaseBytes < $1.peakIncreaseBytes
              })
        else { throw BenchmarkError.missingDecode }
        return ColdDecodeMeasurement(
            decoded: decoded,
            milliseconds: median(coldSamples),
            memory: memory
        )
    }

    private func measureCacheHits(
        _ media: BenchmarkMedia,
        frameIndex: Int,
        maxPixelSize: Int
    ) async throws -> Double {
        let cachedPipeline = RasterPipeline()
        let asset = ImageAsset(url: media.url)
        _ = try await cachedPipeline.decode(
            asset,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        )
        var cacheSamples: [Double] = []
        for _ in 0 ..< 25 {
            try await cacheSamples.append(measure {
                try await cachedPipeline.decode(
                    asset,
                    frameIndex: frameIndex,
                    maxPixelSize: maxPixelSize
                )
            }.milliseconds)
        }
        return median(cacheSamples)
    }

    private func measureFolder(_ corpus: BenchmarkCorpus) async throws -> FolderBenchmarkMeasurement {
        var samples: [Double] = []
        var discoveredFiles = 0
        let defaults = ViewerBehaviorSnapshot.defaults
        let behavior = ViewerBehaviorSnapshot(
            folderNavigationMode: .allSupported,
            windowBrowsingBehavior: defaults.windowBrowsingBehavior,
            zoomBehavior: defaults.zoomBehavior,
            autoplayAnimations: defaults.autoplayAnimations,
            autoplayVideos: defaults.autoplayVideos,
            singleClickTogglesChrome: defaults.singleClickTogglesChrome,
            horizontalSwipeNavigation: defaults.horizontalSwipeNavigation,
            verticalPageSwipeNavigation: defaults.verticalPageSwipeNavigation
        )
        for _ in 0 ..< 5 {
            let measured = try await measure {
                try await FolderCatalogDiscovery().discover(
                    containing: corpus.folderSelection,
                    behavior: behavior
                )
            }
            discoveredFiles = measured.value.assets.count
            samples.append(measured.milliseconds)
        }
        return FolderBenchmarkMeasurement(
            expectedFiles: corpus.folderFileCount,
            discoveredFiles: discoveredFiles,
            discoveryMilliseconds: median(samples)
        )
    }

    private func measure<Value>(
        _ operation: () async throws -> Value
    ) async rethrows -> (value: Value, milliseconds: Double) {
        let started = DispatchTime.now().uptimeNanoseconds
        let value = try await operation()
        let elapsed = DispatchTime.now().uptimeNanoseconds - started
        return (value, Double(elapsed) / 1_000_000)
    }

    private func median(_ samples: [Double]) -> Double {
        let sorted = samples.sorted()
        return sorted[sorted.count / 2]
    }
}

private struct ColdDecodeMeasurement {
    let decoded: RasterDecode
    let milliseconds: Double
    let memory: BenchmarkResidentMemory
}

private enum BenchmarkError: LocalizedError {
    case missingDecode
    case decodeFailed(file: String, frameIndex: Int, maxPixelSize: Int, cause: String)

    var errorDescription: String? {
        switch self {
        case .missingDecode:
            "Benchmark produced no decoded image."
        case let .decodeFailed(file, frameIndex, maxPixelSize, cause):
            "\(file), frame \(frameIndex), \(maxPixelSize) px: \(cause)"
        }
    }
}
