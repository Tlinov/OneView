import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

extension ViewerModelTests {
    /// Raster opens start synchronously. Wait for that specific operation,
    /// not a previous presentation of the same URL or a polling deadline.
    @MainActor
    @discardableResult
    func requireRasterOpening(_ viewer: ViewerModel) async throws -> RasterPresentation {
        let target = try #require(viewer.pendingAsset)
        let opening = try #require(viewer.loadingTask)
        await opening.value
        try #require(viewer.pendingAsset == nil)
        try #require(viewer.replacementFailure == nil)
        let result: (ImageAsset, RasterPresentation)? = if case let .presented(asset, .raster(raster)) = viewer.state {
            (asset, raster)
        } else {
            nil
        }
        let (asset, raster) = try #require(result, "Expected raster at \(target.url), got \(viewer.state)")
        try #require(asset.id == target.id)
        try #require(asset.presentationSessionID == target.presentationSessionID)
        return raster
    }

    @MainActor
    @Test func aFullResolutionImageNeverRestartsTheViewerOnResizeOrZoom() async throws {
        let fixture = try #require(Bundle.module.url(
            forResource: "raster-fidelity-hlg", withExtension: "avif", subdirectory: "Fixtures"
        ))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(fixture.lastPathComponent)
        try FileManager.default.copyItem(at: fixture, to: url)
        let viewer = ViewerModel()
        viewer.open(url)
        let presentation = try await requireRasterOpening(viewer)

        let initialEpoch = viewer.operationEpoch
        let image = presentation.frame.image
        #expect(presentation.decode.isAtResolutionLimit)
        #expect(image.width == Int(presentation.container.sourceGeometry.size.width))
        viewer.updateRenderViewport(size: CGSize(width: 2560, height: 1440), backingScale: 2)
        viewer.requestRender(maxPixelSize: 8192)
        #expect(viewer.operationEpoch == initialEpoch)
        #expect(viewer.inFlightImageRequest == nil)

        let beforeReopen = viewer.operationEpoch
        viewer.open(url)
        let reloaded = try await requireRasterOpening(viewer)
        #expect(viewer.operationEpoch != beforeReopen)
        #expect(reloaded.frame.image !== image)
    }

    @MainActor
    @Test func higherRenderDemandReloadsTheCurrentFrameOnce() async throws {
        let requests = DecodeRequests()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ViewerTestDecoder(
                sourcePixelSize: CGSize(width: 12000, height: 8000),
                requests: requests
            )),

            presentationResolver: presentationResolverFixture(.raster)
        )
        viewer.open(URL(fileURLWithPath: "/tmp/huge.tiff"))
        try await requireRasterOpening(viewer)

        viewer.requestRender(maxPixelSize: 4096)
        try await waitUntil { await requests.contains(maxPixelSize: 4096) }
        await viewer.loadingTask?.value
        #expect(viewer.inFlightImageRequest == nil)

        #expect(await requests.count(maxPixelSize: 4096) == 1)
    }

    @MainActor
    @Test func cappedDecodeKeepsItsActualTierWithoutRepeatingTheSameDemand() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let requests = DecodeRequests()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ViewerTestDecoder(
                sourcePixelSize: CGSize(width: 12000, height: 8000),
                effectiveMaxPixelSize: 512,
                requests: requests
            )),
            presentationResolver: presentationResolverFixture(.raster)
        )
        let url = directory.appendingPathComponent("capped-detail.tiff")
        try Data().write(to: url)
        viewer.open(url)
        try await requireRasterOpening(viewer)

        viewer.requestRender(maxPixelSize: 4096)
        try await waitUntil {
            viewer.completedImageDemand?.covers(
                assetID: url,
                frameIndex: 0,
                maxPixelSize: 4096
            ) == true
        }
        #expect(viewer.completedImageDemand?.effectiveMaxPixelSize == 512)

        let completedSmallerDemandCount = await requests.count(maxPixelSize: 2048)
        let completedEpoch = viewer.operationEpoch
        viewer.requestRender(maxPixelSize: 4096)
        viewer.requestRender(maxPixelSize: 2048)
        #expect(viewer.operationEpoch == completedEpoch)
        #expect(viewer.inFlightImageRequest == nil)
        #expect(await requests.count(maxPixelSize: 4096) == 1)
        #expect(await requests.count(maxPixelSize: 2048) == completedSmallerDemandCount)

        viewer.requestRender(maxPixelSize: 8192)
        try await waitUntil {
            viewer.completedImageDemand?.covers(
                assetID: url,
                frameIndex: 0,
                maxPixelSize: 8192
            ) == true
        }
        #expect(await requests.count(maxPixelSize: 8192) == 1)
        #expect(viewer.completedImageDemand?.effectiveMaxPixelSize == 512)
    }
}
