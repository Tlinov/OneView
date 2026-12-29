import CoreGraphics
import Foundation
@testable import OneView
import Testing

struct DocumentPagePrefetchControllerTests {
    @MainActor
    @Test func prefetchesOnlyAdjacentDocumentPagesAtPreviewResolution() async throws {
        let requests = DocumentPagePrefetchRequests()
        let pipeline = RasterPipeline(decoder: DocumentPagePrefetchDecoder(requests: requests))
        let controller = DocumentPagePrefetchController(pipeline: pipeline)
        defer { controller.cancel() }
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/prefetch.pdf"))

        controller.prefetchNeighbors(of: asset, visibleFrame: decodedFrame(index: 2, count: 5))

        try await waitUntil { await requests.count == 2 }
        let received = await requests.values
        #expect(Set(received.map(\.frameIndex)) == [1, 3])
        #expect(received.allSatisfy { $0.maxPixelSize == ImageRenderPolicy.prefetchMaxPixelSize })
    }

    @MainActor
    @Test func sameTargetsWarmAgainAfterTheirArtifactsAreEvicted() async throws {
        let budget = PresentationMemoryBudget(maximumRetainedBytes: 1 << 20, maximumTransientBytes: 1 << 20)
        let requests = DocumentPagePrefetchRequests()
        let pipeline = RasterPipeline(decoder: DocumentPagePrefetchDecoder(requests: requests), resourceBudget: budget)
        let controller = DocumentPagePrefetchController(pipeline: pipeline)
        defer { controller.cancel() }
        let files = NeighborPrefetchController(
            pipeline: pipeline,
            presentationResolver: PresentationResolver(resolutionOverride: { _ in .raster }),
            sourceRepository: .isolated()
        )
        defer { withExtendedLifetime(files) {} }
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/retry-pages.tiff"))
        let neighbor = ImageAsset(url: URL(fileURLWithPath: "/tmp/retry-neighbor.tiff"))
        let visible = decodedFrame(index: 2, count: 5)
        func request() {
            controller.prefetchNeighbors(of: asset, visibleFrame: visible)
            files.prefetch(catalog: [asset, neighbor], selectedIndex: 0)
        }
        request()
        try await waitUntil { await budget.snapshot().artifacts == 3 }
        await budget.handleMemoryPressure()
        #expect(await budget.snapshot().artifacts == 0)
        request()
        try await waitUntil { await budget.snapshot().artifacts == 3 }
        #expect(await requests.values.map(\.frameIndex).sorted() == [0, 0, 1, 1, 3, 3])
        #expect(await pipeline.cachedPreview(neighbor) != nil)
        #expect(await pipeline.cachedPreview(asset, frameIndex: 1) != nil)
        #expect(await pipeline.cachedPreview(asset, frameIndex: 3) != nil)
    }

    @MainActor
    @Test func movingToAnotherPageCancelsObsoletePrefetch() async throws {
        let requests = DocumentPagePrefetchRequests(blockedFrames: [1, 3])
        let pipeline = RasterPipeline(decoder: DocumentPagePrefetchDecoder(requests: requests))
        let controller = DocumentPagePrefetchController(pipeline: pipeline)
        defer { controller.cancel() }
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/prefetch-cancel.pdf"))

        controller.prefetchNeighbors(of: asset, visibleFrame: decodedFrame(index: 2, count: 6))
        try await waitUntil { await requests.startedFrames == [1, 3] }

        controller.prefetchNeighbors(of: asset, visibleFrame: decodedFrame(index: 5, count: 6))
        try await waitUntil { await requests.cancelledFrames == [1, 3] }
        await requests.releaseAll()
        try await waitUntil { await requests.startedFrames == [1, 3, 4] }
    }

    @MainActor
    @Test func overlappingPageRangesKeepTheirSharedNeighbor() async throws {
        let requests = DocumentPagePrefetchRequests(blockedFrames: [1, 3])
        let pipeline = RasterPipeline(decoder: DocumentPagePrefetchDecoder(requests: requests))
        let controller = DocumentPagePrefetchController(pipeline: pipeline)
        defer { controller.cancel() }
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/prefetch-shared.pdf"))
        controller.prefetchNeighbors(of: asset, visibleFrame: decodedFrame(index: 2, count: 6))
        try await waitUntil { await requests.startedFrames == [1, 3] }

        controller.prefetchNeighbors(of: asset, visibleFrame: decodedFrame(index: 4, count: 6))
        try await waitUntil { await requests.cancelledFrames == [1] }
        await requests.releaseAll()
        try await waitUntil { await pipeline.cachedPreview(asset, frameIndex: 3) != nil }
        try await waitUntil { await requests.startedFrames == [1, 3, 5] }
        #expect(await requests.cancelledFrames == [1])
        #expect(await requests.values.count(where: { $0.frameIndex == 3 }) == 1)
    }

    @MainActor
    @Test func ignoresAnimatedFramesAndCancelsDocumentWork() async throws {
        let requests = DocumentPagePrefetchRequests(blockedFrames: [1])
        let pipeline = RasterPipeline(decoder: DocumentPagePrefetchDecoder(requests: requests))
        let controller = DocumentPagePrefetchController(pipeline: pipeline)
        defer { controller.cancel() }
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/mixed.gif"))

        controller.prefetchNeighbors(of: asset, visibleFrame: decodedFrame(index: 0, count: 3))
        try await waitUntil { await requests.startedFrames == [1] }

        controller.prefetchNeighbors(
            of: asset,
            visibleFrame: decodedFrame(index: 0, count: 3, frameDuration: 0.1)
        )
        try await waitUntil { await requests.cancelledFrames == [1] }

        #expect(await requests.startedFrames == [1])
        await requests.releaseAll()
    }

    private func decodedFrame(
        index: Int,
        count: Int,
        frameDuration: TimeInterval? = nil
    ) -> RasterDecode {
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
            frameIndex: index,
            frameCount: count,
            frameDuration: frameDuration,
            temporalModel: frameDuration == nil
                ? (count == 1 ? .still : .pages(count: count))
                : .animation(RasterFrameTimeline(count: count))
        )
    }

    private func waitUntil(
        timeout: Duration = .seconds(1),
        sourceLocation: SourceLocation = #_sourceLocation,
        _ condition: @escaping @Sendable () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while await !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await condition(), sourceLocation: sourceLocation)
    }
}

private struct DocumentPagePrefetchRequest: Hashable {
    let frameIndex: Int
    let maxPixelSize: Int
}

private actor DocumentPagePrefetchRequests {
    private var blockedFrames: Set<Int>
    private(set) var values: [DocumentPagePrefetchRequest] = []
    private(set) var startedFrames: Set<Int> = []
    private(set) var cancelledFrames: Set<Int> = []
    private var continuations: [CheckedContinuation<Void, Never>] = []

    init(blockedFrames: Set<Int> = []) {
        self.blockedFrames = blockedFrames
    }

    var count: Int {
        values.count
    }

    func record(frameIndex: Int, maxPixelSize: Int) async throws {
        values.append(DocumentPagePrefetchRequest(
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        ))
        startedFrames.insert(frameIndex)
        guard blockedFrames.contains(frameIndex) else { return }

        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                continuations.append(continuation)
            }
        } onCancel: {
            Task { await self.recordCancellation(frameIndex: frameIndex) }
        }
        try Task.checkCancellation()
    }

    func releaseAll() {
        blockedFrames.removeAll()
        continuations.forEach { $0.resume() }
        continuations.removeAll()
    }

    private func recordCancellation(frameIndex: Int) {
        cancelledFrames.insert(frameIndex)
    }
}

private struct DocumentPagePrefetchDecoder: RasterDecoder {
    let requests: DocumentPagePrefetchRequests

    func decode(_: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        try await requests.record(frameIndex: frameIndex, maxPixelSize: maxPixelSize)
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
            frameCount: 6,
            frameDuration: nil,
            temporalModel: .pages(count: 6)
        )
    }
}
