import Foundation
@testable import OneView
import Testing

struct NeighborPrefetchControllerTests {
    @MainActor
    @Test func routesEachAdjacentFileByItsResolvedPresentation() async throws {
        let recorder = PrefetchRecorder()
        let controller = NeighborPrefetchController(
            resolvePlan: { asset in
                asset.url.pathExtension == "mov" ? .video : .raster
            },
            prefetchAsset: { asset, plan, _ in
                await recorder.record(asset: asset, plan: plan)
            }
        )
        defer { withExtendedLifetime(controller) {} }
        let catalog = [
            ImageAsset(url: URL(fileURLWithPath: "/library/a.png")),
            ImageAsset(url: URL(fileURLWithPath: "/library/b.mov")),
            ImageAsset(url: URL(fileURLWithPath: "/library/c.png")),
            ImageAsset(url: URL(fileURLWithPath: "/library/d.png")),
            ImageAsset(url: URL(fileURLWithPath: "/library/e.png")),
        ]

        controller.prefetch(catalog: catalog, selectedIndex: 2)
        try await recorder.waitForCalls(2)

        let calls = await Dictionary(uniqueKeysWithValues: recorder.calls.map { ($0.asset.name, $0.plan) })
        #expect(calls["b.mov"] == .video)
        #expect(calls["d.png"] == .raster)
    }

    @MainActor
    @Test func repeatedSelectionReusesAdmittedNeighbors() async throws {
        let recorder = PrefetchRecorder()
        var admissions = 0
        let controller = NeighborPrefetchController(
            resolvePlan: { _ in .svg },
            isRetained: { asset, plan, _ in await recorder.contains(asset, plan: plan) },
            svgAdmitted: { admissions += 1 },
            prefetchAsset: { asset, plan, _ in
                await recorder.record(asset: asset, plan: plan)
            }
        )
        defer { withExtendedLifetime(controller) {} }
        let catalog = [
            ImageAsset(url: URL(fileURLWithPath: "/library/a.png")),
            ImageAsset(url: URL(fileURLWithPath: "/library/b.png")),
            ImageAsset(url: URL(fileURLWithPath: "/library/c.png")),
        ]

        controller.prefetch(catalog: catalog, selectedIndex: 1)
        try await recorder.waitForCalls(2)
        controller.prefetch(catalog: catalog, selectedIndex: 1)
        try await recorder.waitForRetentionChecks(2)
        #expect(admissions == 2)
        #expect(await recorder.calls.map(\.plan) == [.svg, .svg])
    }

    @MainActor
    @Test func rasterNeighborReachesTheDecoderAtPreviewResolution() async throws {
        let recorder = PrefetchDecodeRecorder()
        let controller = NeighborPrefetchController(
            pipeline: RasterPipeline(decoder: RecordingPrefetchDecoder(recorder: recorder)),
            presentationResolver: PresentationResolver(resolutionOverride: { _ in .raster }),
            sourceRepository: .isolated()
        )
        defer { withExtendedLifetime(controller) {} }
        let catalog = [
            ImageAsset(url: URL(fileURLWithPath: "/library/a.png")),
            ImageAsset(url: URL(fileURLWithPath: "/library/b.png")),
        ]
        controller.prefetch(catalog: catalog, selectedIndex: 0)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await recorder.sizes.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await recorder.sizes == [2048])
    }

    @MainActor
    @Test func sameURLMutationReplacesAnAdmittedSVGWithFreshRaster() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-neighbor-mutation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let neighborURL = directory.appendingPathComponent("neighbor.data")
        let selectedURL = directory.appendingPathComponent("selected.data")
        try Data("semantic".utf8).write(to: neighborURL)
        try Data("selected".utf8).write(to: selectedURL)
        let recorder = PrefetchRecorder()
        let controller = NeighborPrefetchController(
            resolvePlan: { asset in
                try Data(contentsOf: asset.url) == Data("semantic".utf8) ? .svg : .raster
            },
            prefetchAsset: { asset, plan, _ in
                await recorder.record(asset: asset, plan: plan)
            }
        )
        defer { withExtendedLifetime(controller) {} }
        let catalog = [ImageAsset(url: neighborURL), ImageAsset(url: selectedURL)]

        controller.prefetch(catalog: catalog, selectedIndex: 1)
        try await recorder.waitForCalls(1)
        try await Task.sleep(for: .milliseconds(20))
        try Data("raster".utf8).write(to: neighborURL, options: .atomic)
        controller.prefetch(catalog: catalog, selectedIndex: 1)
        try await recorder.waitForCalls(2)

        #expect(await recorder.calls.map(\.plan) == [.svg, .raster])
    }

    @MainActor
    @Test func cancelledAndFailedOutcomesRemainRetryableUntilAdmission() async throws {
        let recorder = PrefetchRecorder(outcomes: [
            .failed,
            .cancelled,
            .admitted,
        ])
        let controller = NeighborPrefetchController(
            resolvePlan: { _ in .svg },
            isRetained: { asset, plan, _ in await recorder.contains(asset, plan: plan) },
            prefetchAsset: { asset, plan, _ in
                await recorder.record(asset: asset, plan: plan)
            }
        )
        defer { withExtendedLifetime(controller) {} }
        let catalog = [
            ImageAsset(url: URL(fileURLWithPath: "/library/retry-neighbor.svg")),
            ImageAsset(url: URL(fileURLWithPath: "/library/selected.png")),
        ]

        // A retry is a new demand. Poll only the recorder, or a slow first
        // response can make the wait itself trigger the next retry.
        for expectedCalls in 1 ... 3 {
            controller.prefetch(catalog: catalog, selectedIndex: 1)
            try await recorder.waitForCalls(expectedCalls)
            let calls = await recorder.calls
            #expect(calls.count == expectedCalls)
        }
        controller.prefetch(catalog: catalog, selectedIndex: 1)
        try await recorder.waitForRetentionChecks(1)
        #expect(await recorder.calls.map(\.plan) == [.svg, .svg, .svg])
    }

    @MainActor
    @Test func selectingANeighborCancelsResolutionBeforeItCanStartAnotherLoad() async {
        let resolver = PressureBoundNeighborResolver()
        let controller = NeighborPrefetchController(
            resolvePlan: resolver.resolve,
            prefetchAsset: { _, _, _ in
                Issue.record("A selected file must not start a second speculative load")
                return .failed
            }
        )
        defer { withExtendedLifetime(controller) {} }
        let catalog = [
            ImageAsset(url: URL(fileURLWithPath: "/library/a.png")),
            ImageAsset(url: URL(fileURLWithPath: "/library/b.png")),
        ]
        controller.prefetch(catalog: catalog, selectedIndex: 0)
        await resolver.waitUntilFirstResolutionStarted()
        controller.prepareVisibleLoad(of: catalog[1].id)
        await resolver.releaseFirstResolution()
        await resolver.waitUntilFirstResolutionReturned()
        #expect(await resolver.wasCancelled)
    }

    @MainActor
    @Test func promotedSVGFinishesTheReadWithoutStartingSpeculativeGraphics() async throws {
        let gate = PressureBoundNeighborResolver()
        let recorder = PrefetchRecorder()
        let controller = NeighborPrefetchController(
            resolvePlan: { _ in .svg },
            isRetained: { asset, plan, _ in await recorder.contains(asset, plan: plan) },
            svgAdmitted: { Issue.record("The visible request owns graphics startup") },
            prefetchAsset: { asset, plan, _ in
                _ = await gate.resolve(asset)
                return await recorder.record(asset: asset, plan: plan)
            }
        )
        defer { withExtendedLifetime(controller) {} }
        let catalog = [
            ImageAsset(url: URL(fileURLWithPath: "/library/a.png")),
            ImageAsset(url: URL(fileURLWithPath: "/library/b.svg")),
        ]
        controller.prefetch(catalog: catalog, selectedIndex: 0)
        await gate.waitUntilFirstResolutionStarted()
        controller.prepareVisibleLoad(of: catalog[1].id)
        await gate.releaseFirstResolution()
        await gate.waitUntilFirstResolutionReturned()
        controller.prefetch(catalog: catalog, selectedIndex: 0)
        try await recorder.waitForRetentionChecks(1)
        #expect(await !gate.wasCancelled)
        #expect(await recorder.calls.map(\.plan) == [.svg])
    }

    @MainActor
    @Test func pressureDuringResolutionCancelsFlightBeforeSourceAdmissionAndRetryWarmsIt() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-neighbor-pressure-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let neighborURL = directory.appendingPathComponent("neighbor.txt")
        let selectedURL = directory.appendingPathComponent("selected.txt")
        try Data("neighbor".utf8).write(to: neighborURL)
        try Data("selected".utf8).write(to: selectedURL)

        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024 * 1024,
            maximumTransientBytes: 1024 * 1024
        )
        let loader = NeighborTextSourceLoader()
        let repository = PresentationSourceRepository(
            textDocumentLoader: { url in await loader.load(url) },
            resourceBudget: budget
        )
        let resolver = PressureBoundNeighborResolver()
        let controller = NeighborPrefetchController(
            memoryBudget: budget,
            resolvePlan: resolver.resolve,
            isRetained: { asset, plan, fingerprint in
                await repository.hasCachedSource(asset, plan: plan, fingerprint: fingerprint)
            },
            prefetchAsset: { asset, plan, token in
                await repository.prefetch(asset, plan: plan, workToken: token)
            }
        )
        defer { withExtendedLifetime(controller) {} }
        let catalog = [ImageAsset(url: neighborURL), ImageAsset(url: selectedURL)]

        controller.prefetch(catalog: catalog, selectedIndex: 1)
        await resolver.waitUntilFirstResolutionStarted()
        await budget.handleMemoryPressure()
        await resolver.releaseFirstResolution()
        await resolver.waitUntilFirstResolutionReturned()

        #expect(await loader.count == 0)
        #expect(await budget.snapshot().neighborArtifacts == 0)

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        // A single new demand must be enough. Reissuing it on each poll cancels
        // the prior reconciliation before a busy executor can complete it.
        controller.prefetch(catalog: catalog, selectedIndex: 1)
        while await budget.snapshot().neighborArtifacts == 0, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(await resolver.count == 2)
        #expect(await loader.count == 1)
        #expect(await budget.snapshot().neighborArtifacts == 1)
    }

    @MainActor
    @Test func liveSVGNeighborNeverEntersThePassiveRasterPipeline() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-svg-prefetch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let svgURL = directory.appendingPathComponent("neighbor.svg")
        try Data(
            "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"20\"/>".utf8
        ).write(to: svgURL)
        let selectedURL = directory.appendingPathComponent("selected.png")
        try Data().write(to: selectedURL)
        let decodeRecorder = PrefetchDecodeRecorder()
        let controller = NeighborPrefetchController(
            pipeline: RasterPipeline(decoder: RecordingPrefetchDecoder(recorder: decodeRecorder)),
            presentationResolver: PresentationResolver(),
            sourceRepository: .isolated()
        )

        defer { withExtendedLifetime(controller) {} }
        controller.prefetch(
            catalog: [ImageAsset(url: svgURL), ImageAsset(url: selectedURL)],
            selectedIndex: 1
        )
        try await Task.sleep(for: .milliseconds(100))

        #expect(await decodeRecorder.sizes.isEmpty)
    }
}

private actor PrefetchDecodeRecorder {
    private(set) var sizes: [Int] = []

    func record(_ size: Int) {
        sizes.append(size)
    }
}

private struct RecordingPrefetchDecoder: RasterDecoder {
    let recorder: PrefetchDecodeRecorder

    func decode(_: URL, frameIndex _: Int, maxPixelSize: Int) async throws -> RasterDecode {
        await recorder.record(maxPixelSize)
        throw PresentationPreparationError.unsupported
    }
}

private actor PrefetchRecorder {
    private var outcomes: [PresentationPrefetchOutcome]
    private var retentionChecks = 0
    private(set) var calls: [(asset: ImageAsset, plan: PresentationPlan)] = []

    init(outcomes: [PresentationPrefetchOutcome] = []) {
        self.outcomes = outcomes
    }

    func contains(_ asset: ImageAsset, plan: PresentationPlan) -> Bool {
        retentionChecks += 1
        return calls.contains { $0.asset.id == asset.id && $0.plan == plan }
    }

    func waitForRetentionChecks(_ count: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while retentionChecks < count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(retentionChecks == count)
    }

    func record(asset: ImageAsset, plan: PresentationPlan) -> PresentationPrefetchOutcome {
        calls.append((asset, plan))
        return outcomes.isEmpty ? .admitted : outcomes.removeFirst()
    }

    func waitForCalls(_ count: Int, timeout: Duration = .seconds(2)) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while calls.count < count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(calls.count >= count)
    }
}

private actor NeighborTextSourceLoader {
    private(set) var count = 0

    func load(_ url: URL) -> TextDocumentLoader.LoadedDocument {
        count += 1
        return TextDocumentLoader.LoadedDocument(
            format: .source(.plain),
            source: "prepared",
            fileSnapshot: .init(
                encoding: .utf8(hasBOM: false),
                snapshot: StableFileContentSnapshot(
                    url: url, data: Data("prepared".utf8),
                    fingerprint: FileContentFingerprint.make(for: url)
                )
            )
        )
    }
}

private actor PressureBoundNeighborResolver {
    private(set) var count = 0
    private(set) var wasCancelled = false
    private var firstResolutionStarted = false
    private var firstResolutionReturned = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var returnWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    func resolve(_: ImageAsset) async -> PresentationPlan {
        count += 1
        if count == 1 {
            firstResolutionStarted = true
            startWaiters.forEach { $0.resume() }
            startWaiters.removeAll()
            await withCheckedContinuation { continuation in
                releaseContinuation = continuation
            }
            wasCancelled = Task.isCancelled
            firstResolutionReturned = true
            returnWaiters.forEach { $0.resume() }
            returnWaiters.removeAll()
        }
        return .text(.source(.plain))
    }

    func waitUntilFirstResolutionStarted() async {
        guard !firstResolutionStarted else { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func releaseFirstResolution() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }

    func waitUntilFirstResolutionReturned() async {
        guard !firstResolutionReturned else { return }
        await withCheckedContinuation { returnWaiters.append($0) }
    }
}
