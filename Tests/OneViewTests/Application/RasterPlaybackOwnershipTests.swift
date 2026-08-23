import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

struct RasterPlaybackOwnershipTests {
    @MainActor
    @Test func eachVisibleRasterAssetOwnsOnePlaybackSessionAndRetiresThePreviousOne() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-raster-playback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = directory.appendingPathComponent("01.gif")
        let secondURL = directory.appendingPathComponent("02.gif")
        try Data().write(to: firstURL)
        try Data().write(to: secondURL)
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: PlaybackOwnershipDecoder(animated: true)),
            presentationResolver: presentationResolverFixture(.raster)
        )

        viewer.open(firstURL)
        let first = try await waitForPresentation(firstURL, in: viewer)
        try await waitUntil { viewer.catalog.count == 2 && viewer.canShowNext }
        #expect(first.playbackSession.isPlaying)

        viewer.showNext()
        let second = try await waitForPresentation(secondURL, in: viewer)

        #expect(first.playbackSession !== second.playbackSession)
        #expect(!first.playbackSession.isPlaying)
        #expect(second.playbackSession.isPlaying)
        viewer.suspendPlayback()
    }

    @MainActor
    @Test func refinementReusesTheVisibleRasterPlaybackOwner() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-raster-refinement-\(UUID().uuidString).png")
        try Data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let probe = PlaybackDecodeProbe()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: PlaybackOwnershipDecoder(probe: probe)),
            presentationResolver: presentationResolverFixture(.raster)
        )

        viewer.open(url)
        let initial = try await waitForPresentation(url, in: viewer)
        viewer.requestRender(maxPixelSize: 4096)
        try await waitUntil { await probe.completed(maxPixelSize: 4096) }
        let refined = try await waitForPresentation(url, in: viewer)

        #expect(initial.playbackSession === refined.playbackSession)
        #expect(!refined.playbackSession.isPlaying)
    }

    @MainActor
    @Test func failedAnimationDecodeReturnsIntentToTheActuallyVisibleFrame() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-raster-failed-frame-\(UUID().uuidString).gif")
        try Data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let preferences = OneViewPreferences()
        preferences.autoplayAnimations = false
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: PlaybackOwnershipDecoder(
                animated: true,
                failingFrameIndex: 2
            )),
            presentationResolver: presentationResolverFixture(.raster),
            preferences: preferences
        )

        viewer.open(url)
        _ = try await waitForPresentation(url, in: viewer)
        viewer.showFrame(at: 1)
        try await waitUntil { viewer.frameIndex == 1 }
        viewer.showFrame(at: 2)
        try await waitUntil { viewer.rasterTargetFrameIndex == 1 }

        #expect(viewer.frameIndex == 1)
        #expect(viewer.rasterTargetFrameIndex == 1)
    }

    @MainActor
    private func waitForPresentation(
        _ url: URL,
        in viewer: ViewerModel
    ) async throws -> RasterPresentation {
        try await waitUntil {
            guard case let .presented(asset, .raster) = viewer.state else { return false }
            return asset.id == url.standardizedFileURL
        }
        guard case let .presented(_, .raster(presentation)) = viewer.state else {
            throw PresentationPreparationError.renderingFailed
        }
        return presentation
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(2),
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

private struct PlaybackOwnershipDecoder: RasterDecoder {
    var animated = false
    var failingFrameIndex: Int?
    var probe: PlaybackDecodeProbe?

    func decode(_: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        if frameIndex == failingFrameIndex {
            throw PresentationPreparationError.renderingFailed
        }
        let context = try #require(CGContext(
            data: nil,
            width: 2,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(context.makeImage())
        await probe?.record(maxPixelSize)
        return RasterDecode(
            image: image,
            sourceGeometry: .pixels(CGSize(width: 12000, height: 8000)),
            formatName: animated ? "GIF" : "PNG",
            frameIndex: frameIndex,
            frameCount: animated ? (failingFrameIndex == nil ? 2 : 3) : 1,
            frameDuration: animated ? 10 : nil,
            temporalModel: animated
                ? .animation(RasterFrameTimeline(count: failingFrameIndex == nil ? 2 : 3))
                : .still
        )
    }
}

private actor PlaybackDecodeProbe {
    private var completedPixelSizes: Set<Int> = []

    func record(_ maxPixelSize: Int) {
        completedPixelSizes.insert(maxPixelSize)
    }

    func completed(maxPixelSize: Int) -> Bool {
        completedPixelSizes.contains(maxPixelSize)
    }
}
