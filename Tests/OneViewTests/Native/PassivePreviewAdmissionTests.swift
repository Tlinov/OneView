import CoreGraphics
import Foundation
@testable import OneView
import Testing

struct PassivePreviewAdmissionTests {
    @Test func urgentPreviewCanReturnButCannotRepopulateCacheAfterPressure() async throws {
        let fixture = try PreviewTestFixture(plan: .svg)
        defer { fixture.remove() }
        let budget = PresentationMemoryBudget(maximumRetainedBytes: 1 << 20, maximumTransientBytes: 8 << 20)
        let renderer = ControlledPassivePreviewRenderer()
        let service = makePreviewService(budget: budget, plan: .svg, renderer: renderer)
        let job = Task(priority: .userInitiated) {
            try await service.preview(for: fixture.url, maximumPixelDimension: 128)
        }
        try await waitForPreviewCondition { await renderer.startCount == 1 }
        #expect(await budget.reservations.values.map(\.priority) == [.requestedPreview])
        await budget.handleMemoryPressure()
        await renderer.releaseAll()
        let first = try await job.value
        #expect(await budget.snapshot().artifacts == 0)
        #expect(await budget.snapshot().reservedBytes == 0)
        let fresh = try await service.preview(for: fixture.url, maximumPixelDimension: 128)
        #expect(fresh.image !== first.image)
        #expect(await renderer.startCount == 2)
        #expect(await budget.snapshot().passiveArtifacts == 1)
    }

    @Test(arguments: [false, true])
    func sharedRasterDecodeAndBoundedDerivativeRespectPressureEpoch(underPressure: Bool) async throws {
        let fixture = try PreviewTestFixture(plan: .raster)
        defer { fixture.remove() }
        let budget = PresentationMemoryBudget(maximumRetainedBytes: 1 << 20, maximumTransientBytes: 8 << 20)
        let decoder = SuspendedPreviewDecoder()
        let pipeline = RasterPipeline(decoder: decoder, resourceBudget: budget, cacheRetention: .passive)
        let renderer = OneViewPassivePreviewPipeline(
            rasterPipeline: pipeline, memoryBudget: budget,
            resolver: PresentationResolver { _ in .raster }
        )
        let service = OneViewPreviewService(renderer: renderer, memoryBudget: budget)
        let large = Task(priority: .userInitiated) {
            try await service.preview(for: fixture.url, maximumPixelDimension: 512)
        }
        try await waitForPreviewCondition { await decoder.requests == [512] }
        let small = Task(priority: .userInitiated) {
            try await service.preview(for: fixture.url, maximumPixelDimension: 128)
        }
        try await waitForPreviewCondition { await pipeline.inFlight.values.first?.consumers.count == 2 }
        if underPressure { await budget.handleMemoryPressure() }
        await decoder.release()
        let pair = try await (large.value, small.value)
        #expect(pair.0.pixelSize == CGSize(width: 512, height: 256))
        #expect(pair.1.pixelSize == CGSize(width: 128, height: 64))
        #expect(pair.1.sourceSize == pair.0.sourceSize)
        #expect(await decoder.requests == [512])
        let snapshot = await budget.snapshot()
        #expect(snapshot.passiveArtifacts == (underPressure ? 0 : 2))
        #expect(snapshot.reservedBytes == 0)
        let fresh = try await service.preview(for: fixture.url, maximumPixelDimension: 512)
        #expect((fresh.image === pair.0.image) == !underPressure)
        #expect(await decoder.requests.count == (underPressure ? 2 : 1))
    }
}

private actor SuspendedPreviewDecoder: RasterDecoder {
    private(set) var requests: [Int] = []
    private var continuation: CheckedContinuation<Void, Never>?

    func decode(_: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        requests.append(maxPixelSize)
        if requests.count == 1 {
            await withCheckedContinuation { continuation = $0 }
        }
        let context = try #require(CGContext(
            data: nil, width: maxPixelSize, height: maxPixelSize / 2, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        return try RasterDecode(
            image: #require(context.makeImage()), sourceGeometry: .pixels(CGSize(width: 1024, height: 512)),
            formatName: "TEST", frameIndex: frameIndex, frameCount: 1, frameDuration: nil, temporalModel: .still
        )
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}
