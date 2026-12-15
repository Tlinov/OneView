import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

struct ViewerPagePrefetchTests {
    @MainActor
    @Test func documentNavigationReusesThePrefetchedPage() async throws {
        let requests = DocumentPageDecodeRequests()
        let viewer = ViewerModel(
            pipeline: isolatedPipeline(
                decoder: DocumentPageDecoder(frameCount: 3, requests: requests)
            ),
            presentationResolver: presentationResolverFixture(.raster)
        )
        viewer.open(URL(fileURLWithPath: "/tmp/prefetched-document.tiff"))
        try await waitUntil {
            guard viewer.visibleDocumentFrameIndex == 0 else { return false }
            return await requests.count(frameIndex: 1, maxPixelSize: 2048) == 1
        }

        viewer.showNextFrame()
        try await waitUntil { viewer.visibleDocumentFrameIndex == 1 }

        #expect(await requests.count(frameIndex: 1, maxPixelSize: 2048) == 1)
    }

    @MainActor
    @Test func selectingAnInFlightPageKeepsItsDecodeAliveUntilTheVisibleRequestJoins() async throws {
        let transition = DocumentPageTransitionProbe()
        let pipeline = isolatedPipeline(decoder: DocumentPageDecoder(frameCount: 2, transition: transition))
        let viewer = ViewerModel(
            pipeline: pipeline,
            presentationResolver: presentationResolverFixture(.raster)
        )
        viewer.open(URL(fileURLWithPath: "/tmp/prefetch-handoff.tiff"))
        await transition.waitUntilPageOneStarts()
        viewer.showNextFrame()
        try await waitUntil { await pipeline.hasSharedDecode(of: 1) }
        await transition.releasePageOneDecodes()
        try await waitUntil { viewer.visibleDocumentFrameIndex == 1 }
        #expect(await transition.pageOneStarts == 1)
        #expect(await !transition.pageOneWasCancelled)
    }

    @MainActor
    @Test func selectingADistantPageCancelsObsoletePrefetchBeforePresentingIt() async throws {
        let transition = DocumentPageTransitionProbe()
        let viewer = ViewerModel(
            pipeline: isolatedPipeline(
                decoder: DocumentPageDecoder(frameCount: 4, transition: transition)
            ),
            presentationResolver: presentationResolverFixture(.raster)
        )
        viewer.open(URL(fileURLWithPath: "/tmp/prefetch-transition.tiff"))
        await transition.waitUntilPageOneStarts()

        viewer.showFrame(at: 2)
        try await waitUntil { viewer.visibleDocumentFrameIndex == 2 }

        #expect(await transition.pageOneWasCancelled)
        #expect(await transition.pageTwoStartedAfterCancellation)
        await transition.releasePageOneDecodes()
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(3),
        _ condition: @escaping @MainActor () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while await !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await condition())
    }

    private func isolatedPipeline(decoder: any RasterDecoder) -> RasterPipeline {
        RasterPipeline(
            decoder: decoder,
            resourceBudget: PresentationMemoryBudget(
                maximumRetainedBytes: 64 * 1024 * 1024,
                maximumTransientBytes: 64 * 1024 * 1024
            )
        )
    }
}

private extension RasterPipeline {
    func hasSharedDecode(of page: Int) -> Bool {
        inFlight.contains { $0.key.sourceFrame.frameIndex == page && $0.value.consumers.count == 2 }
    }
}

private extension ViewerModel {
    var visibleDocumentFrameIndex: Int? {
        guard case let .presented(_, .raster(raster)) = state else { return nil }
        return raster.frame.index
    }
}

private actor DocumentPageDecodeRequests {
    private struct Request {
        let frameIndex: Int
        let maxPixelSize: Int
    }

    private var requests: [Request] = []

    func record(frameIndex: Int, maxPixelSize: Int) {
        requests.append(Request(frameIndex: frameIndex, maxPixelSize: maxPixelSize))
    }

    func count(frameIndex: Int, maxPixelSize: Int) -> Int {
        requests.count(where: {
            $0.frameIndex == frameIndex && $0.maxPixelSize == maxPixelSize
        })
    }
}

private actor DocumentPageTransitionProbe {
    private(set) var pageOneWasCancelled = false
    private(set) var pageTwoStartedAfterCancellation = false
    private(set) var pageOneStarts = 0
    private var pageOneStartContinuations: [CheckedContinuation<Void, Never>] = []
    private var pageOneReleaseContinuations: [CheckedContinuation<Void, Never>] = []
    private var pageOneCancellationContinuations: [CheckedContinuation<Void, Never>] = []

    func beforeDecode(frameIndex: Int) async throws {
        switch frameIndex {
        case 1:
            pageOneStarts += 1
            pageOneStartContinuations.forEach { $0.resume() }
            pageOneStartContinuations.removeAll()
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    pageOneReleaseContinuations.append(continuation)
                }
            } onCancel: {
                Task { await self.recordPageOneCancellation() }
            }
            try Task.checkCancellation()
        case 2:
            if !pageOneWasCancelled {
                await withCheckedContinuation { continuation in
                    pageOneCancellationContinuations.append(continuation)
                }
            }
            pageTwoStartedAfterCancellation = pageOneWasCancelled
        default:
            break
        }
    }

    func waitUntilPageOneStarts() async {
        guard pageOneStarts == 0 else { return }
        await withCheckedContinuation { continuation in
            pageOneStartContinuations.append(continuation)
        }
    }

    func releasePageOneDecodes() {
        pageOneReleaseContinuations.forEach { $0.resume() }
        pageOneReleaseContinuations.removeAll()
    }

    private func recordPageOneCancellation() {
        pageOneWasCancelled = true
        pageOneCancellationContinuations.forEach { $0.resume() }
        pageOneCancellationContinuations.removeAll()
    }
}

private struct DocumentPageDecoder: RasterDecoder {
    let frameCount: Int
    var requests: DocumentPageDecodeRequests?
    var transition: DocumentPageTransitionProbe?

    init(
        frameCount: Int,
        requests: DocumentPageDecodeRequests? = nil,
        transition: DocumentPageTransitionProbe? = nil
    ) {
        self.frameCount = frameCount
        self.requests = requests
        self.transition = transition
    }

    func decode(_: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        try await transition?.beforeDecode(frameIndex: frameIndex)
        await requests?.record(frameIndex: frameIndex, maxPixelSize: maxPixelSize)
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
            frameCount: frameCount,
            frameDuration: nil,
            temporalModel: frameCount == 1 ? .still : .pages(count: frameCount)
        )
    }
}
