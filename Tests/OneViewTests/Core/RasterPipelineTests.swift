import Foundation
@testable import OneView
import Testing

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

    @Test func reloadDoesNotCancelAnotherWindowOrPublishItsLateResult() async throws {
        let probe = CancellableDecodeProbe()
        let pipeline = RasterPipeline(decoder: CancellableDecoder(probe: probe))
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/other-window.raw"))
        let sibling = Task { try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 4096) }
        await probe.waitUntilStarted()
        let reload = Task { try await pipeline.reload(asset, frameIndex: 0, maxPixelSize: 4096) }
        try await waitUntil { await probe.startCount == 2 }
        await probe.release()
        let fresh = try await reload.value
        let previous = try await sibling.value
        #expect(await !probe.wasCancelled)
        #expect(previous.image !== fresh.image)
        let cached = await pipeline.cachedDecoded(asset, frameIndex: 0, satisfying: 4096)
        #expect(cached?.image === fresh.image)
        #expect(await pipeline.detachedFlights.isEmpty)
    }

    @Test func detachedDecodeStopsWhenTheLastWindowCancels() async throws {
        let probe = CancellableDecodeProbe()
        let pipeline = RasterPipeline(decoder: CancellableDecoder(probe: probe))
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/detached-window.raw"))
        let request = Task { try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 4096) }
        await probe.waitUntilStarted()
        await pipeline.invalidate(asset)
        #expect(await pipeline.detachedFlights.count == 1)
        request.cancel()
        try await waitUntil { await probe.wasCancelled }
        await probe.release()
        await #expect(throws: CancellationError.self) { try await request.value }
        #expect(await pipeline.detachedFlights.isEmpty)
        #expect(await pipeline.cachedPreview(asset) == nil)
    }

    func waitUntil(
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

private actor AsyncCompletionProbe {
    private(set) var isFinished = false
    private(set) var wasCancelled = false

    func finish(wasCancelled: Bool) {
        guard !isFinished else { return }
        isFinished = true
        self.wasCancelled = wasCancelled
    }
}
