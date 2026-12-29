import CoreGraphics
import Foundation
@testable import OneView
import Testing

struct FramePlaybackControllerTests {
    @Test func freshPlaybackAnchorsTheChainToNow() {
        let now = ContinuousClock().now
        let deadline = FramePlaybackController.frameDeadline(
            previous: nil,
            now: now,
            duration: .milliseconds(80)
        )
        #expect(deadline == now + .milliseconds(80))
    }

    @Test func onTimeFramesAdvanceByAuthoredDurationWithoutDecodeDrift() {
        let now = ContinuousClock().now
        let previous = now - .milliseconds(30)
        let deadline = FramePlaybackController.frameDeadline(
            previous: previous,
            now: now,
            duration: .milliseconds(80)
        )
        #expect(deadline == previous + .milliseconds(80))
    }

    @Test func lateFrameAdvancesImmediatelyWithoutAccumulatingDebt() {
        let now = ContinuousClock().now
        let previous = now - .milliseconds(500)
        let deadline = FramePlaybackController.frameDeadline(
            previous: previous,
            now: now,
            duration: .milliseconds(80)
        )
        #expect(deadline == now)
    }

    @MainActor
    @Test func scheduledFrameDeliversTheNextIndex() async throws {
        let controller = FramePlaybackController()
        let frame = try RasterDecode(
            image: makePixel(),
            sourceGeometry: .pixels(CGSize(width: 1, height: 1)),
            formatName: "GIF",
            frameIndex: 0,
            frameCount: 3,
            frameDuration: 0.02,
            temporalModel: .animation(RasterFrameTimeline(count: 3))
        )
        var advanced: [Int] = []
        controller.schedule(
            asset: ImageAsset(url: URL(fileURLWithPath: "/tmp/oneview-missing.gif")),
            decode: frame,
            maxPixelSize: 64,
            pipeline: RasterPipeline(),
            advance: { advanced.append($0) }
        )

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(10))
        while advanced.isEmpty, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(advanced == [1])
    }

    @MainActor
    @Test func aPendingDeadlineDoesNotOwnTheController() throws {
        var controller: FramePlaybackController? = FramePlaybackController()
        weak let owner = controller
        try controller?.schedule(
            asset: ImageAsset(url: URL(fileURLWithPath: "/tmp/oneview-release.gif")),
            decode: frame(index: 0, duration: 10),
            maxPixelSize: 64,
            pipeline: RasterPipeline(),
            advance: { _ in Issue.record("A retired controller advanced") }
        )
        controller = nil
        #expect(owner == nil)
    }

    @MainActor
    @Test func qualityRefinementsKeepTheOriginalDeadlineUntilTheTick() throws {
        let controller = FramePlaybackController()
        defer { controller.cancel() }
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/oneview-refinement.gif"))
        let pipeline = RasterPipeline()
        func schedule(_ index: Int, pixels: Int) throws {
            try controller.schedule(
                asset: asset, decode: frame(index: index, duration: 10),
                maxPixelSize: pixels, pipeline: pipeline,
                advance: { _ in Issue.record("Unexpected tick") }
            )
        }
        try schedule(0, pixels: 64)
        let first = try #require(controller.nextDeadline)
        for pixels in [128, 256, 512] {
            try schedule(0, pixels: pixels)
            #expect(controller.nextDeadline == first)
        }
        controller.beginAutomaticFrameTransition()
        try schedule(1, pixels: 512)
        #expect(controller.nextDeadline == first + .seconds(10))
    }

    @MainActor
    @Test func automaticTransitionKeepsTheAuthoredDeadlineChain() throws {
        let controller = FramePlaybackController()
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/oneview-cadence.gif"))
        let frame = try frame(index: 0, duration: 10)

        controller.schedule(
            asset: asset,
            decode: frame,
            maxPixelSize: 64,
            pipeline: RasterPipeline(),
            advance: { _ in Issue.record("A ten-second frame advanced during a synchronous test") }
        )
        let deadline = try #require(controller.nextDeadline)

        controller.beginAutomaticFrameTransition()
        #expect(controller.nextDeadline == deadline)
        controller.cancel()
        #expect(controller.nextDeadline == nil)
    }

    private func frame(index: Int, duration: TimeInterval) throws -> RasterDecode {
        try RasterDecode(
            image: makePixel(),
            sourceGeometry: .pixels(CGSize(width: 1, height: 1)),
            formatName: "GIF",
            frameIndex: index,
            frameCount: 3,
            frameDuration: duration,
            temporalModel: .animation(RasterFrameTimeline(count: 3))
        )
    }

    private func makePixel() throws -> CGImage {
        let context = try #require(CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return try #require(context.makeImage())
    }
}
