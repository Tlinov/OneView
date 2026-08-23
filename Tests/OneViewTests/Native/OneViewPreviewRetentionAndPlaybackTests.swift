import AppKit
import Foundation
@testable import OneView
import Testing

struct OneViewPreviewRetentionAndPlaybackTests {
    @Test func sameSizeRewritesEvictOldFingerprintsByBytesWithoutRetainedGrowth() async throws {
        let fixture = try PreviewTestFixture(plan: .systemPreview)
        defer { fixture.remove() }
        let renderer = FileBackedPassivePreviewRenderer()
        let imageCost = 16 * 16 * 4
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: imageCost,
            maximumTransientBytes: 1024 * 1024
        )
        let service = makePreviewService(
            budget: budget,
            plan: .systemPreview,
            renderer: renderer
        )
        var previousImage: CGImage?

        for byte in UInt8(1) ... UInt8(20) {
            try Data([byte]).write(to: fixture.url, options: .atomic)
            let rendered = try await service.preview(
                for: fixture.url,
                maximumPixelDimension: 128
            )
            let cached = try await service.preview(
                for: fixture.url,
                maximumPixelDimension: 128
            )
            let snapshot = await budget.snapshot()

            #expect(rendered.image === cached.image)
            if let previousImage {
                #expect(rendered.image !== previousImage)
            }
            #expect(snapshot.retainedBytes == imageCost)
            #expect(snapshot.artifacts == 1)
            #expect(snapshot.passiveArtifacts == 1)
            previousImage = rendered.image
        }

        #expect(await renderer.startCount == 20)
    }

    @Test func animatedRasterUsesOnlyPipelineCacheAndNeverStartsPlayback() async throws {
        let fixture = try PreviewTestFixture(plan: .raster)
        defer { fixture.remove() }
        let decoder = AnimatedRasterPreviewDecoder()
        let imageCost = 16 * 16 * 4
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: imageCost,
            maximumTransientBytes: 1024 * 1024
        )
        let pipeline = RasterPipeline(
            decoder: decoder,
            resourceBudget: budget,
            cacheRetention: .passive
        )
        let service = OneViewPreviewService(
            renderer: OneViewPassivePreviewPipeline(
                rasterPipeline: pipeline,
                memoryBudget: budget,
                resolver: PresentationResolver { _ in .raster }
            ),
            memoryBudget: budget
        )

        let first = try await service.preview(for: fixture.url, maximumPixelDimension: 128)
        try await Task.sleep(for: .milliseconds(80))
        let second = try await service.preview(for: fixture.url, maximumPixelDimension: 128)
        let snapshot = await budget.snapshot()

        #expect(first.image === second.image)
        #expect(first.pageOrFrameCount == 3)
        #expect(await decoder.requestedFrames == [0])
        #expect(snapshot.retainedBytes == imageCost)
        #expect(snapshot.artifacts == 1)
        #expect(snapshot.passiveArtifacts == 1)
    }

    @Test func videoPreviewOwnsOnlyAStillPosterAndNeverCreatesPlayback() async throws {
        let fixture = try PreviewTestFixture(plan: .video)
        defer { fixture.remove() }
        let posterRenderer = RecordingVideoPosterRenderer()
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024 * 1024,
            maximumTransientBytes: 32 * 1024 * 1024
        )
        let service = makePreviewService(
            budget: budget,
            plan: .video,
            renderer: CountingPassivePreviewRenderer(),
            videoPosterRenderer: posterRenderer
        )

        let frame = try await service.preview(
            for: fixture.url,
            maximumPixelDimension: 128
        )
        let cached = try await service.preview(
            for: fixture.url,
            maximumPixelDimension: 128
        )

        #expect(frame.kind == .video)
        #expect(frame.image === cached.image)
        #expect(await posterRenderer.requestCount == 1)
        #expect(await budget.snapshot().passiveArtifacts == 1)
    }

    @Test func systemVideoPosterPreservesAuthoredGeometry() async throws {
        let url = try #require(
            Bundle.module.url(
                forResource: "video-playback",
                withExtension: "mov",
                subdirectory: "Fixtures"
            )
        )
        let poster = try await AVFoundationVideoPosterRenderer().renderPoster(
            OneViewPassivePreviewRequest(
                fileURL: url,
                maximumPixelDimension: 32,
                priority: .userInitiated
            )
        )

        #expect(poster.sourceSize == CGSize(width: 64, height: 48))
        #expect(poster.image.width <= 32)
        #expect(poster.image.height <= 32)
    }

    @MainActor
    @Test func memoryPressureDropsThePassiveRenderedFrame() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-budgeted-preview-\(UUID().uuidString).md")
        try Data("# Budgeted preview".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 32 * 1024 * 1024,
            maximumTransientBytes: 1024 * 1024 * 1024
        )
        let service = OneViewPreviewService(
            pipeline: RasterPipeline(
                resourceBudget: budget,
                cacheRetention: .passive
            ),
            resourceBudget: budget
        )

        let first = try await service.preview(for: url, maximumPixelDimension: 320)
        let cached = try await service.preview(for: url, maximumPixelDimension: 320)
        #expect(first.image === cached.image)
        #expect(await budget.snapshot().passiveArtifacts == 1)

        await budget.handleMemoryPressure()
        #expect(await budget.snapshot().passiveArtifacts == 0)
        let renderedAgain = try await service.preview(for: url, maximumPixelDimension: 320)

        #expect(first.image !== renderedAgain.image)
    }
}

func makePreviewBudget() -> PresentationMemoryBudget {
    PresentationMemoryBudget(
        maximumRetainedBytes: 1024 * 1024,
        maximumTransientBytes: 1024 * 1024
    )
}

func makePreviewService(
    budget: PresentationMemoryBudget,
    plan: PresentationPlan,
    renderer: any PassivePreviewRendering,
    videoPosterRenderer: any PassiveVideoPosterRendering = AVFoundationVideoPosterRenderer()
) -> OneViewPreviewService {
    let rasterPipeline = RasterPipeline(
        resourceBudget: budget,
        cacheRetention: .passive
    )
    let renderPipeline = OneViewPassivePreviewPipeline(
        rasterPipeline: rasterPipeline,
        memoryBudget: budget,
        resolver: PresentationResolver { _ in plan },
        renderers: PassivePreviewRendererSet(
            pdf: renderer,
            svg: renderer,
            system: renderer,
            videoPoster: videoPosterRenderer
        )
    )
    return OneViewPreviewService(
        renderer: renderPipeline,
        memoryBudget: budget
    )
}

func waitForPreviewCondition(
    timeout: Duration = .seconds(2),
    _ condition: @escaping @Sendable () async -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while await !condition(), clock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    guard await condition() else { throw PreviewTestError.timedOut }
}
