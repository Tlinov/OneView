import CoreGraphics
import Foundation
import ImageIO
@testable import OneView
import Testing
import UniformTypeIdentifiers

struct RasterPipelineTests {
    @Test func exposesPrefetchedNeighborAsImmediatePreview() async {
        let pipeline = RasterPipeline(decoder: SuccessfulDecoder())
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/neighbor.png"))

        #expect(await pipeline.cachedPreview(asset) == nil)
        await pipeline.prefetch(asset)
        let preview = await pipeline.cachedPreview(asset)

        #expect(preview?.formatName == "TEST")
        #expect(preview?.image.width == 2)
    }

    @Test func coalescesIdenticalConcurrentDecodes() async throws {
        let counter = DecodeCounter()
        let pipeline = RasterPipeline(decoder: CountingDecoder(counter: counter))
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/shared.tiff"))

        let first = Task { try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 2048) }
        let second = Task { try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 2048) }
        _ = try await (first.value, second.value)

        #expect(await counter.value == 1)
    }

    @Test func reusesALargerCachedDecodeForSmallerRenderBudgets() async throws {
        let counter = DecodeCounter()
        let pipeline = RasterPipeline(decoder: CountingDecoder(counter: counter))
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/dominating-cache.tiff"))

        _ = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 4096)
        _ = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 160)

        #expect(await counter.value == 1)
    }

    @Test func processBudgetEvictionRemovesTheMatchingCachedDecode() async throws {
        let counter = DecodeCounter()
        let budget = PresentationMemoryBudget(maximumRetainedBytes: 1024, maximumTransientBytes: 1024 * 1024)
        let pipeline = RasterPipeline(
            decoder: CountingDecoder(counter: counter),
            resourceBudget: budget
        )
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/budgeted-cache.tiff"))

        _ = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 200)
        _ = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 200)
        #expect(await counter.value == 1)

        await budget.handleMemoryPressure()
        _ = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 200)

        #expect(await counter.value == 2)
    }

    @Test func rasterLargerThanTheProcessBudgetRemainsDisplayableButIsNotCached() async throws {
        let counter = DecodeCounter()
        let pipeline = RasterPipeline(
            decoder: CountingDecoder(counter: counter),
            resourceBudget: PresentationMemoryBudget(maximumRetainedBytes: 1, maximumTransientBytes: 1024 * 1024)
        )
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/oversized-cache.tiff"))

        let first = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 200)
        let second = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 200)

        #expect(first.image.width == 2)
        #expect(second.image.width == 2)
        #expect(await counter.value == 2)
    }

    @Test func coalescesASmallerRequestIntoALargerInFlightDecode() async throws {
        let probe = CancellableDecodeProbe()
        let pipeline = RasterPipeline(decoder: CancellableDecoder(probe: probe))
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
        let pipeline = RasterPipeline(decoder: CancellableDecoder(probe: probe))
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
        let pipeline = RasterPipeline(decoder: SuccessfulDecoder())
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/pages.tiff"))

        let first = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 200)
        let second = try await pipeline.decode(asset, frameIndex: 1, maxPixelSize: 200)

        #expect(first.frameIndex == 0)
        #expect(second.frameIndex == 1)
    }

    @Test func processBudgetAloneRetiresOldRasterEntriesAcrossLargeFolders() async throws {
        let probe = DecodeSequenceProbe()
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 32,
            maximumTransientBytes: 1024
        )
        let pipeline = RasterPipeline(
            decoder: SequencedDecoder(name: "decode", outcome: .success, probe: probe),
            resourceBudget: budget
        )
        let firstAsset = ImageAsset(url: URL(fileURLWithPath: "/tmp/indexed-0.tiff"))

        for index in 0 ... 16 {
            let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/indexed-\(index).tiff"))
            _ = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 4096)
        }
        _ = try await pipeline.decode(firstAsset, frameIndex: 0, maxPixelSize: 4096)

        #expect(await budget.snapshot().retainedBytes <= 32)
        #expect(await probe.calls.count == 18)
    }

    @Test func externalFileChangeInvalidatesAnAssetCreatedBeforeTheChange() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-pipeline-freshness-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([0]).write(to: url)
        let counter = DecodeCounter()
        let pipeline = RasterPipeline(decoder: CountingDecoder(counter: counter))
        let staleAssetSnapshot = ImageAsset(url: url)

        _ = try await pipeline.decode(staleAssetSnapshot, frameIndex: 0, maxPixelSize: 200)
        try Data([0, 1]).write(to: url)
        _ = try await pipeline.decode(staleAssetSnapshot, frameIndex: 0, maxPixelSize: 200)

        #expect(await counter.value == 2)
    }

    @Test func sameSizeRewriteWithRestoredMTimeInvalidatesTheCachedDecode() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-pipeline-ctime-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("AAAA".utf8).write(to: url)
        let originalMTime = try #require(
            FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        )
        let originalFingerprint = FileContentFingerprint.make(for: url)
        let counter = DecodeCounter()
        let pipeline = RasterPipeline(decoder: CountingDecoder(counter: counter))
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
            .appendingPathComponent("oneview-pipeline-symlink-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let targetURL = directory.appendingPathComponent("target.png")
        let linkURL = directory.appendingPathComponent("linked.png")
        try Data([0]).write(to: targetURL)
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: targetURL)
        let counter = DecodeCounter()
        let pipeline = RasterPipeline(decoder: CountingDecoder(counter: counter))
        let asset = ImageAsset(url: linkURL)

        _ = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 200)
        try Data([0, 1]).write(to: targetURL)
        _ = try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 200)

        #expect(await counter.value == 2)
    }

    @Test func cancelsDecodeWorkWhenItsLastConsumerLeaves() async throws {
        let probe = CancellableDecodeProbe()
        let pipeline = RasterPipeline(decoder: CancellableDecoder(probe: probe))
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
        let pipeline = RasterPipeline(decoder: CancellableDecoder(probe: probe))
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
        let cancellationReceipt = AsyncCompletionProbe()
        let cancelledWaiter = Task {
            do {
                _ = try await first.value
                await cancellationReceipt.finish(wasCancelled: false)
            } catch {
                await cancellationReceipt.finish(wasCancelled: error is CancellationError)
            }
        }
        try await waitUntil { await cancellationReceipt.isFinished }
        #expect(await cancellationReceipt.wasCancelled)

        await probe.release()
        await cancelledWaiter.value
        let decoded = try await second.value
        #expect(decoded.formatName == "TEST")
        #expect(await probe.startCount == 1)
        #expect(await !probe.wasCancelled)
    }

    @Test func sourceReplacementReplansBeforeDecodingTheNewRaster() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-raster-replan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("source.png")
        let replacement = directory.appendingPathComponent("replacement.png")
        try writePNG(width: 16, height: 16, to: url)
        try writePNG(width: 1024, height: 768, to: replacement)

        let maximumTransientBytes = 64 * 1024 * 1024
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 16 * 1024 * 1024,
            maximumTransientBytes: maximumTransientBytes
        )
        let blocker = ReservationBlocker()
        let heldReservation = Task {
            try await budget.withReservation(
                cost: maximumTransientBytes,
                priority: .visible
            ) {
                await blocker.hold()
            }
        }
        await blocker.waitUntilHeld()

        let pipeline = RasterPipeline(
            decoder: ImageIORasterDecoder(memoryBudget: budget),
            resourceBudget: budget
        )
        let decode = Task {
            try await pipeline.decode(
                ImageAsset(url: url),
                frameIndex: 0,
                maxPixelSize: 2048
            )
        }
        try await waitUntil { await budget.snapshot().waitingReservations == 1 }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: replacement)

        await blocker.release()
        try await heldReservation.value
        let result = try await decode.value

        #expect(result.sourceGeometry == .pixels(CGSize(width: 1024, height: 768)))
        #expect(result.image.width == 1024)
        #expect(result.image.height == 768)
        #expect(await budget.snapshot().reservedBytes == 0)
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

    private func writePNG(width: Int, height: Int, to url: URL) throws {
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.15, green: 0.35, blue: 0.75, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ))
        try CGImageDestinationAddImage(destination, #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}

private actor ReservationBlocker {
    private var held = false
    private var released = false
    private var heldContinuations: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuations: [CheckedContinuation<Void, Never>] = []

    func hold() async {
        held = true
        heldContinuations.forEach { $0.resume() }
        heldContinuations.removeAll()
        guard !released else { return }
        await withCheckedContinuation { continuation in
            releaseContinuations.append(continuation)
        }
    }

    func waitUntilHeld() async {
        guard !held else { return }
        await withCheckedContinuation { continuation in
            heldContinuations.append(continuation)
        }
    }

    func release() {
        released = true
        releaseContinuations.forEach { $0.resume() }
        releaseContinuations.removeAll()
    }
}

private actor AsyncCompletionProbe {
    private(set) var isFinished = false
    private(set) var wasCancelled = false

    func finish(wasCancelled: Bool) {
        guard !isFinished else { return }
        isFinished = true
        self.wasCancelled = wasCancelled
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

private struct SequencedDecoder: RasterDecoder {
    let name: String
    let outcome: SequencedDecoderOutcome
    let probe: DecodeSequenceProbe

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        await probe.record(name)
        switch outcome {
        case .unsupported:
            throw PresentationPreparationError.unsupported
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

private struct CountingDecoder: RasterDecoder {
    let counter: DecodeCounter

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        try await counter.record()
        return try await SuccessfulDecoder().decode(
            url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        )
    }
}

private struct SuccessfulDecoder: RasterDecoder {
    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> RasterDecode {
        let context = CGContext(
            data: nil,
            width: 2,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return RasterDecode(
            image: context.makeImage()!,
            sourceGeometry: .pixels(CGSize(width: 2, height: 1)),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 1,
            frameDuration: nil,
            temporalModel: .still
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

private struct CancellableDecoder: RasterDecoder {
    let probe: CancellableDecodeProbe

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        try await probe.run()
        return try await SuccessfulDecoder().decode(
            url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        )
    }
}
