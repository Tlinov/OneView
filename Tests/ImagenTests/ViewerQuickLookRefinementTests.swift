import CoreGraphics
import Foundation
@testable import Imagen
import Testing

struct ViewerQuickLookRefinementTests {
    @MainActor
    @Test func repeatedIdenticalRenderDemandDoesNotRestartInFlightDecode() async throws {
        let requests = QuickLookRefinementRequests()
        let gate = QuickLookRefinementGate(blockedMaxPixelSizes: [4096])
        let viewer = ViewerModel(pipeline: ImagePipeline(decoders: [
            GatedQuickLookRefinementDecoder(requests: requests, gate: gate),
        ]))
        viewer.open(URL(fileURLWithPath: "/tmp/huge.psd"))
        try await waitUntil { viewer.readyImageWidth == 1 }

        viewer.requestRender(maxPixelSize: 4096)
        try await waitUntil { await requests.count(maxPixelSize: 4096) == 1 }
        viewer.requestRender(maxPixelSize: 4096)
        try await Task.sleep(for: .milliseconds(30))

        #expect(await requests.count(maxPixelSize: 4096) == 1)
        await gate.release(maxPixelSize: 4096)
        try await waitUntil { viewer.readyImageWidth == 2 }
    }

    @MainActor
    @Test func higherInFlightDemandSatisfiesLowerDemandAndKeepsLatestDemand() async throws {
        let requests = QuickLookRefinementRequests()
        let gate = QuickLookRefinementGate(blockedMaxPixelSizes: [6144])
        let viewer = ViewerModel(pipeline: ImagePipeline(decoders: [
            GatedQuickLookRefinementDecoder(requests: requests, gate: gate, frameCount: 2),
        ]))
        viewer.open(URL(fileURLWithPath: "/tmp/huge.psd"))
        try await waitUntil { viewer.readyImageWidth == 1 }

        viewer.requestRender(maxPixelSize: 6144)
        try await waitUntil { await requests.count(maxPixelSize: 6144) == 1 }
        viewer.requestRender(maxPixelSize: 3072)
        try await Task.sleep(for: .milliseconds(30))

        #expect(await requests.count(maxPixelSize: 3072) == 0)
        #expect(await requests.count(maxPixelSize: 6144) == 1)
        await gate.release(maxPixelSize: 6144)
        try await waitUntil { viewer.readyImageWidth == 3 }

        viewer.showFrame(at: 1)
        try await waitUntil { await requests.count(maxPixelSize: 3072) == 1 }
        #expect(viewer.readyFrameIndex == 1)
    }

    @MainActor
    @Test func inferredGeometryStaysStableWhenRefinementReplacesRaster() async throws {
        let viewer = ViewerModel(pipeline: ImagePipeline(decoders: [
            GatedQuickLookRefinementDecoder(),
        ]))
        viewer.open(URL(fileURLWithPath: "/tmp/vector.psd"))
        try await waitUntil {
            viewer.readySourceGeometry == .inferredPoints(CGSize(width: 2048, height: 1024))
        }

        viewer.requestRender(maxPixelSize: 4096)
        try await waitUntil { viewer.readyImageWidth == 2 }

        #expect(viewer.readySourceGeometry == .inferredPoints(CGSize(width: 2048, height: 1024)))
    }

    @MainActor
    @Test func refinementKeepsTheBestVisibleRasterUntilReplacementIsReady() async throws {
        let requests = QuickLookRefinementRequests()
        let gate = QuickLookRefinementGate(blockedMaxPixelSizes: [6144])
        let viewer = ViewerModel(pipeline: ImagePipeline(decoders: [
            GatedQuickLookRefinementDecoder(requests: requests, gate: gate),
        ]))
        viewer.open(URL(fileURLWithPath: "/tmp/vector.psd"))
        try await waitUntil { viewer.readyImageWidth == 1 }

        viewer.requestRender(maxPixelSize: 4096)
        try await waitUntil { viewer.readyImageWidth == 2 }
        viewer.requestRender(maxPixelSize: 6144)
        try await waitUntil { await requests.count(maxPixelSize: 6144) == 1 }

        #expect(viewer.readyImageWidth == 2)
        await gate.release(maxPixelSize: 6144)
        try await waitUntil { viewer.readyImageWidth == 3 }
    }

    @MainActor
    @Test func failedAnimatedRefinementRestoresTheFrameAdvance() async throws {
        let requests = QuickLookRefinementRequests()
        let viewer = ViewerModel(pipeline: ImagePipeline(decoders: [
            FailingQuickLookRefinementDecoder(
                requests: requests,
                failedMaxPixelSizes: [4096],
                frameCount: 2,
                frameDuration: 0.15
            ),
        ]))
        viewer.open(URL(fileURLWithPath: "/tmp/animated.psd"))
        try await waitUntil { viewer.readyFrameIndex == 0 }

        viewer.requestRender(maxPixelSize: 4096)
        try await waitUntil {
            await requests.count(frameIndex: 1, maxPixelSize: 4096) == 1
        }
        try await waitUntil { viewer.frameIndex == 1 }

        #expect(viewer.isAnimationPlaying)
    }

    @MainActor
    @Test func failedDemandIsSuppressedUntilTheDemandChanges() async throws {
        let requests = QuickLookRefinementRequests()
        let viewer = ViewerModel(pipeline: ImagePipeline(decoders: [
            FailingQuickLookRefinementDecoder(
                requests: requests,
                failedMaxPixelSizes: [4096, 6144]
            ),
        ]))
        viewer.open(URL(fileURLWithPath: "/tmp/failing.psd"))
        try await waitUntil { viewer.readyImageWidth == 1 }

        viewer.requestRender(maxPixelSize: 4096)
        try await waitUntil { await requests.count(maxPixelSize: 4096) == 1 }
        try await Task.sleep(for: .milliseconds(20))
        viewer.requestRender(maxPixelSize: 4096)
        try await Task.sleep(for: .milliseconds(20))
        #expect(await requests.count(maxPixelSize: 4096) == 1)

        viewer.requestRender(maxPixelSize: 6144)
        try await waitUntil { await requests.count(maxPixelSize: 6144) == 1 }
        try await Task.sleep(for: .milliseconds(20))
        viewer.requestRender(maxPixelSize: 4096)
        try await waitUntil { await requests.count(maxPixelSize: 4096) == 2 }
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(5),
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
    var readySourceGeometry: ImageSourceGeometry? {
        guard case let .presented(_, .raster(raster)) = state else { return nil }
        return raster.frame.sourceGeometry
    }

    var readyImageWidth: Int? {
        guard case let .presented(_, .raster(raster)) = state else { return nil }
        return raster.frame.image.width
    }

    var readyFrameIndex: Int? {
        guard case let .presented(_, .raster(raster)) = state else { return nil }
        return raster.frame.frameIndex
    }
}

private actor QuickLookRefinementRequests {
    private struct Request {
        let frameIndex: Int
        let maxPixelSize: Int
    }

    private var requests: [Request] = []

    func record(frameIndex: Int, maxPixelSize: Int) {
        requests.append(Request(frameIndex: frameIndex, maxPixelSize: maxPixelSize))
    }

    func count(maxPixelSize: Int) -> Int {
        requests.count(where: { $0.maxPixelSize == maxPixelSize })
    }

    func count(frameIndex: Int, maxPixelSize: Int) -> Int {
        requests.count(where: {
            $0.frameIndex == frameIndex && $0.maxPixelSize == maxPixelSize
        })
    }
}

private actor QuickLookRefinementGate {
    private let blockedMaxPixelSizes: Set<Int>
    private var releasedMaxPixelSizes: Set<Int> = []
    private var continuations: [Int: [CheckedContinuation<Void, Never>]] = [:]

    init(blockedMaxPixelSizes: Set<Int>) {
        self.blockedMaxPixelSizes = blockedMaxPixelSizes
    }

    func waitIfNeeded(for maxPixelSize: Int) async {
        guard blockedMaxPixelSizes.contains(maxPixelSize),
              !releasedMaxPixelSizes.contains(maxPixelSize)
        else { return }
        await withCheckedContinuation { continuation in
            continuations[maxPixelSize, default: []].append(continuation)
        }
    }

    func release(maxPixelSize: Int) {
        releasedMaxPixelSizes.insert(maxPixelSize)
        continuations.removeValue(forKey: maxPixelSize)?.forEach { $0.resume() }
    }
}

private struct GatedQuickLookRefinementDecoder: ImageDecoder {
    var requests: QuickLookRefinementRequests?
    var gate: QuickLookRefinementGate?
    var frameCount = 1

    func decode(_: URL, frameIndex: Int, maxPixelSize: Int) async throws -> DecodedImage {
        await requests?.record(frameIndex: frameIndex, maxPixelSize: maxPixelSize)
        await gate?.waitIfNeeded(for: maxPixelSize)
        try Task.checkCancellation()
        let context = CGContext(
            data: nil,
            width: max(maxPixelSize / ImageRenderPolicy.prefetchMaxPixelSize, 1),
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return DecodedImage(
            image: context.makeImage()!,
            sourceGeometry: .inferredPoints(CGSize(
                width: CGFloat(maxPixelSize),
                height: CGFloat(maxPixelSize / 2)
            )),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: frameCount,
            frameDuration: nil
        )
    }
}

private struct FailingQuickLookRefinementDecoder: ImageDecoder {
    let requests: QuickLookRefinementRequests
    let failedMaxPixelSizes: Set<Int>
    var frameCount = 1
    var frameDuration: TimeInterval?

    func decode(_: URL, frameIndex: Int, maxPixelSize: Int) async throws -> DecodedImage {
        await requests.record(frameIndex: frameIndex, maxPixelSize: maxPixelSize)
        if frameIndex == 0, failedMaxPixelSizes.contains(maxPixelSize) {
            throw RefinementFailure.expected
        }
        let context = CGContext(
            data: nil,
            width: max(maxPixelSize / ImageRenderPolicy.prefetchMaxPixelSize, 1),
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return DecodedImage(
            image: context.makeImage()!,
            sourceGeometry: .inferredPoints(CGSize(width: maxPixelSize, height: maxPixelSize)),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: frameCount,
            frameDuration: frameDuration
        )
    }

    private enum RefinementFailure: Error {
        case expected
    }
}
