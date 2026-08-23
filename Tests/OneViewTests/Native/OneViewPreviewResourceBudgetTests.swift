import CoreGraphics
import Foundation
@testable import OneView
import Testing

struct OneViewPreviewFlightAndAdmissionTests {
    @Test func identicalWaitersSharePreparationAndOneCancellationKeepsItAlive() async throws {
        let fixture = try PreviewTestFixture(plan: .systemPreview)
        defer { fixture.remove() }
        let renderer = ControlledPassivePreviewRenderer()
        let budget = makePreviewBudget()
        let service = makePreviewService(
            budget: budget,
            plan: .systemPreview,
            renderer: renderer
        )

        let first = Task {
            try await service.preview(for: fixture.url, maximumPixelDimension: 128)
        }
        try await waitForPreviewCondition { await renderer.startCount == 1 }
        let second = Task {
            try await service.preview(for: fixture.url, maximumPixelDimension: 128)
        }
        try await Task.sleep(for: .milliseconds(20))

        first.cancel()
        await #expect(throws: CancellationError.self) {
            try await first.value
        }
        #expect(await renderer.startCount == 1)
        #expect(await renderer.cancellationCount == 0)
        await renderer.releaseAll()

        let rendered = try await second.value
        let cached = try await service.preview(for: fixture.url, maximumPixelDimension: 128)
        let snapshot = await budget.snapshot()

        #expect(rendered.image === cached.image)
        #expect(await renderer.startCount == 1)
        #expect(snapshot.reservations == 0)
        #expect(snapshot.retainedBytes == rendered.image.byteCount)
        #expect(snapshot.passiveArtifacts == 1)
    }

    @Test func cancellingEveryWaiterStopsSharedPreparationAndReleasesReservation() async throws {
        let fixture = try PreviewTestFixture(plan: .systemPreview)
        defer { fixture.remove() }
        let renderer = ControlledPassivePreviewRenderer()
        let budget = makePreviewBudget()
        let service = makePreviewService(
            budget: budget,
            plan: .systemPreview,
            renderer: renderer
        )

        let first = Task {
            try await service.preview(for: fixture.url, maximumPixelDimension: 128)
        }
        try await waitForPreviewCondition { await renderer.startCount == 1 }
        let second = Task {
            try await service.preview(for: fixture.url, maximumPixelDimension: 128)
        }
        try await Task.sleep(for: .milliseconds(20))

        first.cancel()
        second.cancel()

        await #expect(throws: CancellationError.self) { try await first.value }
        await #expect(throws: CancellationError.self) { try await second.value }
        try await waitForPreviewCondition {
            let snapshot = await budget.snapshot()
            return await renderer.cancellationCount == 1
                && snapshot.reservations == 0
        }

        let snapshot = await budget.snapshot()
        #expect(snapshot.reservedBytes == 0)
        #expect(snapshot.artifacts == 0)

        await renderer.releaseAll()
        _ = try await service.preview(for: fixture.url, maximumPixelDimension: 128)
        #expect(await renderer.startCount == 2)
    }

    @Test func memoryPressureCancelsPassivePreparationButPreservesVisiblePreparation() async throws {
        let passiveFixture = try PreviewTestFixture(plan: .systemPreview)
        let visibleFixture = try PreviewTestFixture(plan: .systemPreview)
        defer {
            passiveFixture.remove()
            visibleFixture.remove()
        }
        let passiveRenderer = ControlledPassivePreviewRenderer()
        let visibleRenderer = ControlledPassivePreviewRenderer()
        let passiveBudget = makePreviewBudget()
        let visibleBudget = makePreviewBudget()
        let passiveService = makePreviewService(
            budget: passiveBudget,
            plan: .systemPreview,
            renderer: passiveRenderer
        )
        let visibleService = makePreviewService(
            budget: visibleBudget,
            plan: .systemPreview,
            renderer: visibleRenderer
        )

        let passive = Task.detached(priority: .background) {
            try await passiveService.preview(
                for: passiveFixture.url,
                maximumPixelDimension: 128
            )
        }
        let visible = Task.detached(priority: .userInitiated) {
            try await visibleService.preview(
                for: visibleFixture.url,
                maximumPixelDimension: 128
            )
        }
        try await waitForPreviewCondition {
            let passiveStarts = await passiveRenderer.startCount
            let visibleStarts = await visibleRenderer.startCount
            return passiveStarts == 1 && visibleStarts == 1
        }

        await passiveBudget.handleMemoryPressure()
        await visibleBudget.handleMemoryPressure()

        await #expect(throws: CancellationError.self) { try await passive.value }
        try await waitForPreviewCondition { await passiveBudget.snapshot().reservations == 0 }
        #expect(await passiveRenderer.cancellationCount == 1)
        #expect(await visibleRenderer.cancellationCount == 0)
        #expect(await visibleBudget.snapshot().reservations == 1)

        await visibleRenderer.releaseAll()
        _ = try await visible.value
        #expect(await visibleBudget.snapshot().reservations == 0)
    }

    @Test func everyNonRasterFamilyAcquiresTheTransientBudgetBeforeRendering() async throws {
        let plans: [PresentationPlan] = [
            .svg,
            .video,
            .text(.markdown),
            .systemPreview,
        ]

        for plan in plans {
            let fixture = try PreviewTestFixture(plan: plan)
            let renderer = CountingPassivePreviewRenderer()
            let budget = PresentationMemoryBudget(
                maximumRetainedBytes: 1024 * 1024,
                maximumTransientBytes: 1
            )
            let service = makePreviewService(
                budget: budget,
                plan: plan,
                renderer: renderer
            )
            defer { fixture.remove() }

            do {
                _ = try await service.preview(
                    for: fixture.url,
                    maximumPixelDimension: 64
                )
                Issue.record("Expected transient admission to reject \(plan)")
            } catch let error as PresentationMemoryError {
                guard case let .transientLimitExceeded(requestedBytes, maximumBytes) = error else {
                    Issue.record("Unexpected memory error for \(plan): \(error)")
                    continue
                }
                let minimumRequest = if case .text = plan { 1 } else { 64 * 64 * 4 }
                #expect(requestedBytes >= minimumRequest)
                #expect(maximumBytes == 1)
            } catch {
                Issue.record("Unexpected error for \(plan): \(error)")
            }

            #expect(await renderer.startCount == 0)
            #expect(await budget.snapshot().reservations == 0)
        }
    }

    @Test func renderingFailureLeavesNoFlightReservationOrArtifact() async throws {
        let fixture = try PreviewTestFixture(plan: .systemPreview)
        defer { fixture.remove() }
        let renderer = FailingPassivePreviewRenderer()
        let budget = makePreviewBudget()
        let service = makePreviewService(
            budget: budget,
            plan: .systemPreview,
            renderer: renderer
        )

        for _ in 0 ..< 2 {
            await #expect(throws: PreviewTestError.renderingFailed) {
                try await service.preview(for: fixture.url, maximumPixelDimension: 128)
            }
            let snapshot = await budget.snapshot()
            #expect(snapshot.reservations == 0)
            #expect(snapshot.artifacts == 0)
        }

        #expect(await renderer.startCount == 2)
    }
}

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

private func makePreviewBudget() -> PresentationMemoryBudget {
    PresentationMemoryBudget(
        maximumRetainedBytes: 1024 * 1024,
        maximumTransientBytes: 1024 * 1024
    )
}

private func makePreviewService(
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

private func waitForPreviewCondition(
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

private struct PreviewTestFixture {
    let url: URL

    init(plan: PresentationPlan) throws {
        let pathExtension = switch plan {
        case .raster: "gif"
        case .pdf: "pdf"
        case .svg: "svg"
        case .video: "mov"
        case .text: "md"
        case .systemPreview: "oneview-test"
        }
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-preview-\(UUID().uuidString)")
            .appendingPathExtension(pathExtension)
        try Data([0]).write(to: url)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

private actor ControlledPassivePreviewRenderer: PassivePreviewRendering {
    private(set) var startCount = 0
    private(set) var cancellationCount = 0
    private var released = false
    private var cancelled: Set<UUID> = []
    private var continuations: [UUID: CheckedContinuation<Void, Never>] = [:]

    func render(_ request: PassivePreviewRequest) async throws -> PassivePreviewArtifact {
        startCount += 1
        let id = UUID()
        await withTaskCancellationHandler {
            await waitForRelease(id)
        } onCancel: {
            Task { await self.cancel(id) }
        }
        try Task.checkCancellation()
        return try makePassiveArtifact(byte: 0x7F, request: request)
    }

    func releaseAll() {
        released = true
        let waiting = continuations.values
        continuations.removeAll()
        waiting.forEach { $0.resume() }
    }

    private func waitForRelease(_ id: UUID) async {
        guard !released, cancelled.remove(id) == nil else { return }
        await withCheckedContinuation { continuation in
            continuations[id] = continuation
        }
    }

    private func cancel(_ id: UUID) {
        cancellationCount += 1
        if let continuation = continuations.removeValue(forKey: id) {
            continuation.resume()
        } else {
            cancelled.insert(id)
        }
    }
}

private actor CountingPassivePreviewRenderer: PassivePreviewRendering {
    private(set) var startCount = 0

    func render(_ request: PassivePreviewRequest) async throws -> PassivePreviewArtifact {
        startCount += 1
        return try makePassiveArtifact(byte: 0x55, request: request)
    }
}

private actor FailingPassivePreviewRenderer: PassivePreviewRendering {
    private(set) var startCount = 0

    func render(_: PassivePreviewRequest) async throws -> PassivePreviewArtifact {
        startCount += 1
        throw PreviewTestError.renderingFailed
    }
}

private actor FileBackedPassivePreviewRenderer: PassivePreviewRendering {
    private(set) var startCount = 0

    func render(_ request: PassivePreviewRequest) async throws -> PassivePreviewArtifact {
        startCount += 1
        let byte = try Data(contentsOf: request.url).first ?? 0
        return try makePassiveArtifact(byte: byte, request: request)
    }
}

private actor RecordingVideoPosterRenderer: PassiveVideoPosterRendering {
    private(set) var requestCount = 0

    func renderPoster(
        _ request: OneViewPassivePreviewRequest
    ) async throws -> PassiveVideoPoster {
        requestCount += 1
        let image = try makePreviewImage(byte: 0xA5)
        return PassiveVideoPoster(
            image: image,
            sourceSize: CGSize(width: image.width, height: image.height),
            formatName: request.fileURL.pathExtension.uppercased()
        )
    }
}

private actor AnimatedRasterPreviewDecoder: RasterDecoder {
    private(set) var requestedFrames: [Int] = []

    func decode(
        _ url: URL,
        frameIndex: Int,
        maxPixelSize: Int
    ) async throws -> RasterDecode {
        try await decode(RasterDecodeRequest(
            url: url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize,
            priority: Task.currentPriority
        ))
    }

    func decode(_ request: RasterDecodeRequest) async throws -> RasterDecode {
        requestedFrames.append(request.frameIndex)
        let image = try makePreviewImage(byte: UInt8(request.frameIndex))
        return RasterDecode(
            image: image,
            sourceGeometry: .pixels(CGSize(width: image.width, height: image.height)),
            formatName: "ANIMATED TEST",
            frameIndex: request.frameIndex,
            frameCount: 3,
            frameDuration: 0.02,
            temporalModel: .animation(RasterFrameTimeline(count: 3))
        )
    }
}

private enum PreviewTestError: Error {
    case renderingFailed
    case imageCreationFailed
    case timedOut
}

private func makePassiveArtifact(
    byte: UInt8,
    request: PassivePreviewRequest
) throws -> PassivePreviewArtifact {
    let image = try makePreviewImage(byte: byte)
    return PassivePreviewArtifact(
        image: image,
        sourceGeometry: .pixels(CGSize(width: image.width, height: image.height)),
        formatName: "TEST",
        itemIndex: request.itemIndex,
        itemCount: 1
    )
}

private func makePreviewImage(byte: UInt8) throws -> CGImage {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(
        data: nil,
        width: 16,
        height: 16,
        bitsPerComponent: 8,
        bytesPerRow: 16 * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { throw PreviewTestError.imageCreationFailed }
    let component = CGFloat(byte) / 255
    context.setFillColor(red: component, green: 0.25, blue: 0.75, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
    guard let image = context.makeImage() else {
        throw PreviewTestError.imageCreationFailed
    }
    return image
}

private extension CGImage {
    var byteCount: Int {
        bytesPerRow * height
    }
}
