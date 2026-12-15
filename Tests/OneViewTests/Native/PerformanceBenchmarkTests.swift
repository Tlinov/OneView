import Foundation
@testable import OneView
import Testing

@Suite(
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["ONEVIEW_BENCHMARK"] == "1")
)
struct PerformanceBenchmarkTests {
    @Test func recordsDecodeCacheAndFolderPerformance() async throws {
        let environment = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let output = URL(fileURLWithPath: environment["ONEVIEW_BENCHMARK_OUTPUT"]
            ?? root.appendingPathComponent("Build/Benchmarks/latest.json").path)
        let external = environment["ONEVIEW_BENCHMARK_CORPUS"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        let approved = ReleasePerformanceBudgets.shared.manifest
        let corpus = try await BenchmarkCorpus(
            workDirectory: output.deletingLastPathComponent().appendingPathComponent("SyntheticCorpus"),
            externalDirectory: external,
            rasterBudget: approved.raster,
            folderBudget: approved.folder
        )

        var decodes: [DecodeBenchmarkMeasurement] = []
        for media in corpus.media {
            let firstFrame = try await measureFrame(
                media,
                tier: .viewport,
                frameIndex: 0,
                maxPixelSize: approved.raster.viewportPixelDimension
            )
            decodes.append(firstFrame)
            if firstFrame.frameCount > 1 {
                try await decodes.append(measureFrame(
                    media,
                    tier: .viewport,
                    frameIndex: 1,
                    maxPixelSize: approved.raster.viewportPixelDimension
                ))
            }
            try await decodes.append(measureFrame(
                media,
                tier: .detail,
                frameIndex: 0,
                maxPixelSize: approved.raster.detailPixelDimension
            ))
        }
        let folder = try await measureFolder(corpus)
        report(decodes)
        let corpusComponents = corpus.media.map { media in
            let manifest = media.manifest
            return "\(manifest.name)|\(manifest.origin)|\(manifest.bytes)|\(manifest.sha256)"
        } + ["folder|\(corpus.folderFileCount)|\(corpus.folderSelection.lastPathComponent)"]
        let receipt = try BenchmarkReceipt(
            identity: .current(corpusHash: BenchmarkCorpusIdentity.hash(corpusComponents)),
            environment: .current(),
            rasterBudget: approved.raster,
            folderBudget: approved.folder,
            corpus: corpus.media.map(\.manifest),
            decodes: decodes,
            folder: folder
        )
        try receipt.write(to: output)

        print("OneView benchmark: \(decodes.count) decode paths, \(folder.discoveredFiles) folder files")
        print("Receipt: \(output.path)")
        #expect(folder.discoveredFiles == corpus.folderFileCount)
    }

    private func report(_ decodes: [DecodeBenchmarkMeasurement]) {
        for decode in decodes {
            print(
                "\(decode.tier.rawValue) \(decode.file)#\(decode.frameIndex): " +
                    "cold p95 \(decode.pipelineCold.p95) ms, " +
                    "cache p95 \(decode.cacheHit.p95) ms"
            )
        }
    }

    private func measureFrame(
        _ media: BenchmarkMedia,
        tier: RasterBenchmarkTier,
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
            tier: tier,
            frameIndex: frameIndex,
            frameCount: decoded.frameCount,
            requestedMaxPixelSize: maxPixelSize,
            effectiveMaxPixelSize: decoded.effectiveMaxPixelSize,
            sourceWidth: Int(decoded.sourceGeometry.size.width),
            sourceHeight: Int(decoded.sourceGeometry.size.height),
            rasterWidth: decoded.image.width,
            rasterHeight: decoded.image.height,
            rasterBytes: decoded.image.bytesPerRow * decoded.image.height,
            pipelineCold: cold.metric,
            cacheHit: cacheHitMilliseconds,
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
        for _ in 0 ..< BenchmarkMillisecondsMetric.minimumSamples {
            let measured = try await measure {
                try await decodeColdSample(
                    media,
                    frameIndex: frameIndex,
                    maxPixelSize: maxPixelSize
                )
            }
            representative = measured.value
            coldSamples.append(measured.milliseconds)
        }
        for _ in 0 ..< 3 {
            let measured = try await BenchmarkProcessMemory.measurePeak {
                try await decodeColdSample(
                    media,
                    frameIndex: frameIndex,
                    maxPixelSize: maxPixelSize
                )
            }
            memorySamples.append(measured.memory)
        }
        guard let decoded = representative,
              let memory = memorySamples.max(by: {
                  $0.peakIncreaseBytes < $1.peakIncreaseBytes
              })
        else { throw BenchmarkError.missingDecode }
        return ColdDecodeMeasurement(
            decoded: decoded,
            metric: BenchmarkMillisecondsMetric(coldSamples),
            memory: memory
        )
    }

    private func decodeColdSample(
        _ media: BenchmarkMedia,
        frameIndex: Int,
        maxPixelSize: Int
    ) async throws -> RasterDecode {
        do {
            return try await RasterPipeline().decode(
                ImageAsset(url: media.url),
                frameIndex: frameIndex,
                maxPixelSize: maxPixelSize
            )
        } catch {
            throw BenchmarkError.decodeFailed(
                file: media.url.lastPathComponent,
                frameIndex: frameIndex,
                maxPixelSize: maxPixelSize,
                cause: String(describing: error)
            )
        }
    }

    private func measureCacheHits(
        _ media: BenchmarkMedia,
        frameIndex: Int,
        maxPixelSize: Int
    ) async throws -> BenchmarkMillisecondsMetric {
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
        return BenchmarkMillisecondsMetric(cacheSamples)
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
            svgScriptPolicy: defaults.svgScriptPolicy,
            singleClickTogglesChrome: defaults.singleClickTogglesChrome,
            horizontalSwipeNavigation: defaults.horizontalSwipeNavigation,
            verticalPageSwipeNavigation: defaults.verticalPageSwipeNavigation
        )
        for _ in 0 ..< BenchmarkMillisecondsMetric.minimumSamples {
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
            discovery: BenchmarkMillisecondsMetric(samples)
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
}

private struct ColdDecodeMeasurement {
    let decoded: RasterDecode
    let metric: BenchmarkMillisecondsMetric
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
