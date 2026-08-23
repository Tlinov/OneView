import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

struct ViewerPagePresentationLifecycleTests {
    @MainActor
    @Test func rapidNavigationPublishesOnlyThePageThatIsActuallyVisible() async throws {
        let gate = PageDecodeGate(blockedFrame: 2)
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: GatedPageDecoder(gate: gate)),

            presentationResolver: presentationResolverFixture(.raster)
        )
        viewer.open(URL(fileURLWithPath: "/tmp/atomic-pages.tiff"))
        try await waitUntil { viewer.visibleFrameIndex == 0 }

        viewer.showFrame(at: 2)
        await gate.waitUntilBlockedFrameStarts()

        #expect(viewer.frameIndex == 0)
        #expect(viewer.visibleFrameIndex == 0)

        viewer.showNextFrame()
        try await waitUntil { viewer.visibleFrameIndex == 3 }

        #expect(viewer.frameIndex == 3)
        #expect(viewer.frameCount == 4)

        await gate.releaseBlockedFrame()
        try await Task.sleep(for: .milliseconds(30))
        #expect(viewer.visibleFrameIndex == 3)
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
}

private extension ViewerModel {
    var visibleFrameIndex: Int? {
        guard case let .presented(_, .raster(raster)) = state else { return nil }
        return raster.frame.index
    }
}

private actor PageDecodeGate {
    private let blockedFrame: Int
    private var didStartBlockedFrame = false
    private var startContinuations: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuations: [CheckedContinuation<Void, Never>] = []

    init(blockedFrame: Int) {
        self.blockedFrame = blockedFrame
    }

    func waitIfNeeded(frameIndex: Int) async throws {
        guard frameIndex == blockedFrame else { return }
        didStartBlockedFrame = true
        startContinuations.forEach { $0.resume() }
        startContinuations.removeAll()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                releaseContinuations.append(continuation)
            }
        } onCancel: {
            Task { await self.releaseBlockedFrame() }
        }
        try Task.checkCancellation()
    }

    func waitUntilBlockedFrameStarts() async {
        guard !didStartBlockedFrame else { return }
        await withCheckedContinuation { continuation in
            startContinuations.append(continuation)
        }
    }

    func releaseBlockedFrame() {
        releaseContinuations.forEach { $0.resume() }
        releaseContinuations.removeAll()
    }
}

private struct GatedPageDecoder: RasterDecoder {
    let gate: PageDecodeGate

    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> RasterDecode {
        try await gate.waitIfNeeded(frameIndex: frameIndex)
        let context = CGContext(
            data: nil,
            width: 4,
            height: 3,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return RasterDecode(
            image: context.makeImage()!,
            sourceGeometry: .points(CGSize(width: 400, height: 300)),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 4,
            frameDuration: nil,
            temporalModel: .pages(count: 4)
        )
    }
}
