import CoreGraphics
import Foundation
@testable import Imagen
import Testing

struct ImagePipelineTests {
    @Test func fallsBackToTheNextDecoder() async throws {
        let pipeline = ImagePipeline(decoders: [FailingDecoder(), SuccessfulDecoder()])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/example.rare"))

        let decoded = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 200)

        #expect(decoded.formatName == "TEST")
    }

    @Test func triesDecodersSequentiallyWithoutPreflightUntilFirstSuccess() async throws {
        let probe = DecodeSequenceProbe()
        let pipeline = ImagePipeline(decoders: [
            SequencedDecoder(name: "first", outcome: .unsupported, probe: probe),
            SequencedDecoder(name: "second", outcome: .success, probe: probe),
            SequencedDecoder(name: "third", outcome: .success, probe: probe),
        ])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/example.rare"))

        let decoded = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 200)

        #expect(decoded.formatName == "TEST")
        #expect(await probe.calls == ["first", "second"])
        #expect(await probe.callCount(for: "second") == 1)
    }

    @Test func exposesPrefetchedNeighborAsImmediatePreview() async {
        let pipeline = ImagePipeline(decoders: [SuccessfulDecoder()])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/neighbor.png"))

        #expect(await pipeline.cachedPreview(asset) == nil)
        await pipeline.prefetch(asset)
        let preview = await pipeline.cachedPreview(asset)

        #expect(preview?.formatName == "TEST")
        #expect(preview?.image.width == 2)
    }

    @Test func coalescesIdenticalConcurrentDecodes() async throws {
        let counter = DecodeCounter()
        let pipeline = ImagePipeline(decoders: [CountingDecoder(counter: counter)])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/shared.tiff"))

        let first = Task { try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 2048) }
        let second = Task { try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 2048) }
        _ = try await (first.value, second.value)

        #expect(await counter.value == 1)
    }

    @Test func reusesALargerCachedDecodeForSmallerRenderBudgets() async throws {
        let counter = DecodeCounter()
        let pipeline = ImagePipeline(decoders: [CountingDecoder(counter: counter)])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/dominating-cache.tiff"))

        _ = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 4096)
        _ = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 160)

        #expect(await counter.value == 1)
    }

    @Test func coalescesASmallerRequestIntoALargerInFlightDecode() async throws {
        let probe = CancellableDecodeProbe()
        let pipeline = ImagePipeline(decoders: [CancellableDecoder(probe: probe)])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/dominating-flight.raw"))

        let large = Task {
            try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 4096)
        }
        await probe.waitUntilStarted()
        let small = Task {
            try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 160)
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(await probe.startCount == 1)
        await probe.release()

        _ = try await (large.value, small.value)
        #expect(await probe.startCount == 1)
    }

    @Test func startsANewDecodeWhenTheInFlightRasterCannotMeetHigherDemand() async throws {
        let probe = CancellableDecodeProbe()
        let pipeline = ImagePipeline(decoders: [CancellableDecoder(probe: probe)])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/non-dominating-flight.raw"))

        let small = Task {
            try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 160)
        }
        await probe.waitUntilStarted()
        let large = Task {
            try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 4096)
        }
        try await waitUntil { await probe.startCount == 2 }
        await probe.release()

        _ = try await (small.value, large.value)
        #expect(await probe.startCount == 2)
    }

    @Test func keepsFramesAsDistinctCacheEntries() async throws {
        let pipeline = ImagePipeline(decoders: [SuccessfulDecoder()])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/pages.tiff"))

        let first = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 200)
        let second = try await pipeline.decode(asset, frameIndex: 1, maxPixelSize: 200)

        #expect(first.frameIndex == 0)
        #expect(second.frameIndex == 1)
    }

    @Test func boundsTheDominanceIndexAcrossLargeFolders() async throws {
        let probe = DecodeSequenceProbe()
        let pipeline = ImagePipeline(decoders: [
            SequencedDecoder(name: "decode", outcome: .success, probe: probe),
        ])
        var newestAsset: ImageAsset?

        for index in 0 ... 256 {
            let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/indexed-\(index).tiff"))
            newestAsset = asset
            _ = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 4096)
        }
        _ = try await pipeline.decode(
            #require(newestAsset),
            frameIndex: 0,
            maxPixelSize: 160
        )

        #expect(await pipeline.indexedSourceFrameCount <= ImagePipeline.maximumIndexedSourceFrames)
        #expect(await probe.calls.count == 257)
    }

    @Test func externalFileChangeInvalidatesAnAssetCreatedBeforeTheChange() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-pipeline-freshness-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([0]).write(to: url)
        let counter = DecodeCounter()
        let pipeline = ImagePipeline(decoders: [CountingDecoder(counter: counter)])
        let staleAssetSnapshot = ImageAsset(url: url)

        _ = try await pipeline.decode(staleAssetSnapshot, frameIndex: 0, maxPixelSize: 200)
        try Data([0, 1]).write(to: url)
        _ = try await pipeline.decode(staleAssetSnapshot, frameIndex: 0, maxPixelSize: 200)

        #expect(await counter.value == 2)
    }

    @Test func sameSizeRewriteWithRestoredMTimeInvalidatesTheCachedDecode() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-pipeline-ctime-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("AAAA".utf8).write(to: url)
        let originalMTime = try #require(
            FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        )
        let originalFingerprint = FileContentFingerprint.make(for: url)
        let counter = DecodeCounter()
        let pipeline = ImagePipeline(decoders: [CountingDecoder(counter: counter)])
        let asset = ImageAsset(url: url)

        _ = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 200)
        try await Task.sleep(for: .milliseconds(10))
        try Data("BBBB".utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: originalMTime],
            ofItemAtPath: url.path
        )

        #expect(FileContentFingerprint.make(for: url) != originalFingerprint)
        _ = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 200)
        #expect(await counter.value == 2)
    }

    @Test func changeToASymlinkTargetInvalidatesTheCachedDecode() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-pipeline-symlink-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let targetURL = directory.appendingPathComponent("target.png")
        let linkURL = directory.appendingPathComponent("linked.png")
        try Data([0]).write(to: targetURL)
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: targetURL)
        let counter = DecodeCounter()
        let pipeline = ImagePipeline(decoders: [CountingDecoder(counter: counter)])
        let asset = ImageAsset(url: linkURL)

        _ = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 200)
        try Data([0, 1]).write(to: targetURL)
        _ = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 200)

        #expect(await counter.value == 2)
    }

    @Test func cancelsDecodeWorkWhenItsLastConsumerLeaves() async throws {
        let probe = CancellableDecodeProbe()
        let pipeline = ImagePipeline(decoders: [CancellableDecoder(probe: probe)])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/obsolete.raw"))

        let request = Task {
            try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 4096)
        }
        await probe.waitUntilStarted()
        request.cancel()
        try await waitUntil { await probe.wasCancelled }
        await probe.release()

        await #expect(throws: CancellationError.self) {
            try await request.value
        }
    }

    @Test func oneCancelledConsumerDoesNotAbortSharedDecode() async throws {
        let probe = CancellableDecodeProbe()
        let pipeline = ImagePipeline(decoders: [CancellableDecoder(probe: probe)])
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/shared.raw"))

        let first = Task {
            try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 4096)
        }
        await probe.waitUntilStarted()
        let second = Task {
            try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 4096)
        }
        try await Task.sleep(for: .milliseconds(20))
        first.cancel()
        await probe.release()

        await #expect(throws: CancellationError.self) {
            try await first.value
        }
        let decoded = try await second.value
        #expect(decoded.formatName == "TEST")
        #expect(await probe.startCount == 1)
        #expect(await !probe.wasCancelled)
    }

    private func waitUntil(
        timeout: Duration = .seconds(1),
        _ condition: @escaping @Sendable () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while await !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await condition())
    }
}

private actor DecodeSequenceProbe {
    private(set) var calls: [String] = []

    func record(_ name: String) {
        calls.append(name)
    }

    func callCount(for name: String) -> Int {
        calls.count(where: { $0 == name })
    }
}

private enum SequencedDecoderOutcome {
    case unsupported
    case success
}

private struct SequencedDecoder: ImageDecoder {
    let name: String
    let outcome: SequencedDecoderOutcome
    let probe: DecodeSequenceProbe

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> DecodedImage {
        await probe.record(name)
        switch outcome {
        case .unsupported:
            throw ImageDecodingError.unsupported
        case .success:
            return try await SuccessfulDecoder().decode(
                url,
                frameIndex: frameIndex,
                maxPixelSize: maxPixelSize
            )
        }
    }
}

private actor DecodeCounter {
    private(set) var value = 0

    func record() async throws {
        value += 1
        try await Task.sleep(for: .milliseconds(20))
    }
}

private struct CountingDecoder: ImageDecoder {
    let counter: DecodeCounter

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> DecodedImage {
        try await counter.record()
        return try await SuccessfulDecoder().decode(
            url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        )
    }
}

private struct FailingDecoder: ImageDecoder {
    func decode(_: URL, frameIndex _: Int, maxPixelSize _: Int) async throws -> DecodedImage {
        throw ImageDecodingError.unsupported
    }
}

private struct SuccessfulDecoder: ImageDecoder {
    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> DecodedImage {
        let context = CGContext(
            data: nil,
            width: 2,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return DecodedImage(
            image: context.makeImage()!,
            sourceGeometry: .pixels(CGSize(width: 2, height: 1)),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 1,
            frameDuration: nil
        )
    }
}

private actor CancellableDecodeProbe {
    private(set) var startCount = 0
    private(set) var wasCancelled = false
    private var isReleased = false
    private var startContinuations: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuations: [CheckedContinuation<Void, Never>] = []

    func run() async throws {
        startCount += 1
        startContinuations.forEach { $0.resume() }
        startContinuations.removeAll()
        await withTaskCancellationHandler {
            await waitUntilReleased()
        } onCancel: {
            Task { await self.recordCancellation() }
        }
        try Task.checkCancellation()
    }

    func waitUntilStarted() async {
        guard startCount == 0 else { return }
        await withCheckedContinuation { continuation in
            startContinuations.append(continuation)
        }
    }

    func release() {
        isReleased = true
        releaseContinuations.forEach { $0.resume() }
        releaseContinuations.removeAll()
    }

    private func waitUntilReleased() async {
        guard !isReleased else { return }
        await withCheckedContinuation { continuation in
            releaseContinuations.append(continuation)
        }
    }

    private func recordCancellation() {
        wasCancelled = true
    }
}

private struct CancellableDecoder: ImageDecoder {
    let probe: CancellableDecodeProbe

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> DecodedImage {
        try await probe.run()
        return try await SuccessfulDecoder().decode(
            url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        )
    }
}
