import CoreGraphics
import Foundation
@testable import OneView
import Testing

struct RasterPrefetchPressureTests {
    @Test func pressureCancelsPrefetchBeforeLateDecodeCanEnterCache() async {
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024,
            maximumTransientBytes: 1024 * 1024
        )
        let probe = PressureBoundDecodeProbe()
        let pipeline = RasterPipeline(
            decoder: PressureBoundDecoder(probe: probe),
            resourceBudget: budget
        )
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/pressure-prefetch.png"))
        let first = Task { await pipeline.prefetch(asset, maxPixelSize: 200) }
        await probe.waitUntilFirstDecodeStarted()

        await budget.handleMemoryPressure()
        await probe.releaseFirstDecode()

        #expect(await first.value == .cancelled)
        #expect(await pipeline.cachedDecoded(asset, frameIndex: 0, satisfying: 200) == nil)
        #expect(await budget.snapshot().neighborArtifacts == 0)

        #expect(await pipeline.prefetch(asset, maxPixelSize: 200) == .admitted)
        #expect(await probe.count == 2)
        #expect(await pipeline.cachedDecoded(asset, frameIndex: 0, satisfying: 200) != nil)
    }

    @Test func visibleDecodeCoalescedIntoPrefetchAdmitsToCacheAfterPressureInvalidatesPrefetchToken() async throws {
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024,
            maximumTransientBytes: 1024 * 1024
        )
        let probe = PressureBoundDecodeProbe()
        let pipeline = RasterPipeline(
            decoder: PressureBoundDecoder(probe: probe),
            resourceBudget: budget
        )
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/pressure-coalesced.png"))
        let prefetch = Task { await pipeline.prefetch(asset, maxPixelSize: 200) }
        await probe.waitUntilFirstDecodeStarted()
        let visible = Task {
            try await pipeline.decode(asset, frameIndex: 0, maxPixelSize: 200, priority: .userInitiated)
        }
        try await Task.sleep(for: .milliseconds(15))

        await budget.handleMemoryPressure()
        await probe.releaseFirstDecode()

        #expect(await prefetch.value == .cancelled)
        let decoded = try await visible.value
        #expect(decoded.image.width == 2)
        #expect(await probe.count == 1)
        #expect(await pipeline.cachedDecoded(asset, frameIndex: 0, satisfying: 200) != nil)
    }
}

private actor PressureBoundDecodeProbe {
    private(set) var count = 0
    private var firstDecodeStarted = false
    private var firstDecodeStartedWaiters: [CheckedContinuation<Void, Never>] = []
    private var firstDecodeRelease: CheckedContinuation<Void, Never>?

    func run() async {
        count += 1
        if count == 1 {
            firstDecodeStarted = true
            firstDecodeStartedWaiters.forEach { $0.resume() }
            firstDecodeStartedWaiters.removeAll()
            await withCheckedContinuation { continuation in
                firstDecodeRelease = continuation
            }
        }
    }

    func waitUntilFirstDecodeStarted() async {
        guard !firstDecodeStarted else { return }
        await withCheckedContinuation { continuation in
            firstDecodeStartedWaiters.append(continuation)
        }
    }

    func releaseFirstDecode() {
        firstDecodeRelease?.resume()
        firstDecodeRelease = nil
    }
}

private struct PressureBoundDecoder: RasterDecoder {
    let probe: PressureBoundDecodeProbe

    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> RasterDecode {
        await probe.run()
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
