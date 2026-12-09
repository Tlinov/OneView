import Foundation
@testable import OneView
import Testing

struct NeighborPrefetchControllerTests {
    @MainActor
    @Test func givesRasterPixelsOnlyToRasterAndSemanticDemandToVideo() async throws {
        let recorder = PrefetchRecorder()
        let controller = NeighborPrefetchController(
            resolvePlan: { asset in
                asset.url.pathExtension == "mov" ? .video : .raster
            },
            prefetchAsset: { asset, _, demand, _ in
                recorder.record(asset: asset, demand: demand)
                return .admitted
            }
        )
        let catalog = [
            ImageAsset(url: URL(fileURLWithPath: "/library/a.png")),
            ImageAsset(url: URL(fileURLWithPath: "/library/b.mov")),
            ImageAsset(url: URL(fileURLWithPath: "/library/c.png")),
            ImageAsset(url: URL(fileURLWithPath: "/library/d.png")),
            ImageAsset(url: URL(fileURLWithPath: "/library/e.png")),
        ]

        controller.prefetch(catalog: catalog, selectedIndex: 2, maxPixelSize: 3072)
        try await recorder.waitForCalls(2)
        try await Task.sleep(for: .milliseconds(40))

        let calls = Dictionary(uniqueKeysWithValues: recorder.calls.map { ($0.asset.name, $0.demand) })
        #expect(calls["b.mov"] == .semantic)
        #expect(calls["d.png"] == .raster(
            maxPixelSize: ImageRenderPolicy.maximumCacheablePrefetchPixelSize
        ))
    }

    @MainActor
    @Test func semanticCompletionIsIndependentOfLaterPixelDemand() async throws {
        let recorder = PrefetchRecorder()
        let controller = NeighborPrefetchController(
            resolvePlan: { _ in .svg },
            prefetchAsset: { asset, _, demand, _ in
                recorder.record(asset: asset, demand: demand)
                return .admitted
            }
        )
        let catalog = [
            ImageAsset(url: URL(fileURLWithPath: "/library/a.png")),
            ImageAsset(url: URL(fileURLWithPath: "/library/b.png")),
            ImageAsset(url: URL(fileURLWithPath: "/library/c.png")),
        ]

        controller.prefetch(catalog: catalog, selectedIndex: 1, maxPixelSize: 512)
        try await recorder.waitForCalls(2)
        controller.prefetch(catalog: catalog, selectedIndex: 1, maxPixelSize: 8192)
        try await Task.sleep(for: .milliseconds(40))
        #expect(recorder.calls.count == 2)
        #expect(recorder.calls.allSatisfy { $0.demand == .semantic })
    }

    @MainActor
    @Test func neverRequestsBelowThePrefetchFloor() async throws {
        let recorder = PrefetchRecorder()
        let controller = NeighborPrefetchController(
            resolvePlan: { _ in .raster },
            prefetchAsset: { asset, _, demand, _ in
                recorder.record(asset: asset, demand: demand)
                return .admitted
            }
        )
        let catalog = [
            ImageAsset(url: URL(fileURLWithPath: "/library/a.png")),
            ImageAsset(url: URL(fileURLWithPath: "/library/b.png")),
        ]

        controller.prefetch(catalog: catalog, selectedIndex: 0, maxPixelSize: 512)
        try await recorder.waitForCalls(1)

        #expect(recorder.calls.map(\.demand) == [
            .raster(maxPixelSize: ImageRenderPolicy.prefetchMaxPixelSize),
        ])
    }

    @MainActor
    @Test func sameURLMutationReplacesSemanticCompletionWithFreshRasterDemand() async throws {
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
            prefetchAsset: { asset, _, demand, _ in
                recorder.record(asset: asset, demand: demand)
                return .admitted
            }
        )
        let catalog = [ImageAsset(url: neighborURL), ImageAsset(url: selectedURL)]

        controller.prefetch(catalog: catalog, selectedIndex: 1, maxPixelSize: 512)
        try await recorder.waitForCalls(1)
        try await Task.sleep(for: .milliseconds(20))
        try Data("raster".utf8).write(to: neighborURL, options: .atomic)
        controller.prefetch(catalog: catalog, selectedIndex: 1, maxPixelSize: 512)
        try await recorder.waitForCalls(2)

        #expect(recorder.calls.map(\.demand) == [
            .semantic,
            .raster(maxPixelSize: ImageRenderPolicy.prefetchMaxPixelSize),
        ])
    }

    @MainActor
    @Test func cancelledAndFailedOutcomesRemainRetryableUntilAdmission() async throws {
        let recorder = SequencedPrefetchRecorder(outcomes: [
            .failed,
            .cancelled,
            .admitted,
        ])
        let controller = NeighborPrefetchController(
            resolvePlan: { _ in .svg },
            prefetchAsset: { asset, _, demand, _ in
                recorder.record(asset: asset, demand: demand)
            }
        )
        let catalog = [
            ImageAsset(url: URL(fileURLWithPath: "/library/retry-neighbor.svg")),
            ImageAsset(url: URL(fileURLWithPath: "/library/selected.png")),
        ]

        for expectedCalls in 1 ... 3 {
            try await requestPrefetch(
                controller,
                catalog: catalog,
                selectedIndex: 1,
                until: expectedCalls,
                recorder: recorder
            )
        }
        controller.prefetch(catalog: catalog, selectedIndex: 1, maxPixelSize: 512)
        try await Task.sleep(for: .milliseconds(40))

        #expect(recorder.callCount == 3)
        #expect(recorder.demands == [.semantic, .semantic, .semantic])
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
            prefetchAsset: { asset, plan, _, token in
                await repository.prefetch(asset, plan: plan, workToken: token)
            }
        )
        let catalog = [ImageAsset(url: neighborURL), ImageAsset(url: selectedURL)]

        controller.prefetch(catalog: catalog, selectedIndex: 1, maxPixelSize: 512)
        await resolver.waitUntilFirstResolutionStarted()
        await budget.handleMemoryPressure()
        await resolver.releaseFirstResolution()
        await resolver.waitUntilFirstResolutionReturned()

        #expect(await loader.count == 0)
        #expect(await budget.snapshot().neighborArtifacts == 0)

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while await loader.count == 0, clock.now < deadline {
            controller.prefetch(catalog: catalog, selectedIndex: 1, maxPixelSize: 512)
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
            pipeline: RasterPipeline(decoder: RecordingPrefetchDecoder(recorder: decodeRecorder))
        )

        controller.prefetch(
            catalog: [ImageAsset(url: svgURL), ImageAsset(url: selectedURL)],
            selectedIndex: 1,
            maxPixelSize: 2048
        )
        try await Task.sleep(for: .milliseconds(100))

        #expect(await decodeRecorder.count == 0)
    }

    @MainActor
    private func requestPrefetch(
        _ controller: NeighborPrefetchController,
        catalog: [ImageAsset],
        selectedIndex: Int,
        until expectedCalls: Int,
        recorder: SequencedPrefetchRecorder
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while recorder.callCount < expectedCalls, clock.now < deadline {
            controller.prefetch(
                catalog: catalog,
                selectedIndex: selectedIndex,
                maxPixelSize: 512
            )
            try await Task.sleep(for: .milliseconds(5))
        }
        try await recorder.waitForCalls(expectedCalls)
        #expect(recorder.callCount == expectedCalls)
    }
}

private actor PrefetchDecodeRecorder {
    private(set) var count = 0

    func record() {
        count += 1
    }
}

private struct RecordingPrefetchDecoder: RasterDecoder {
    let recorder: PrefetchDecodeRecorder

    func decode(_: URL, frameIndex _: Int, maxPixelSize _: Int) async throws -> RasterDecode {
        await recorder.record()
        throw PresentationPreparationError.unsupported
    }
}

private final class PrefetchRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [(asset: ImageAsset, demand: NeighborPrefetchDemand)] = []

    var calls: [(asset: ImageAsset, demand: NeighborPrefetchDemand)] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func record(asset: ImageAsset, demand: NeighborPrefetchDemand) {
        lock.lock()
        recorded.append((asset, demand))
        lock.unlock()
    }

    func waitForCalls(_ count: Int, timeout: Duration = .seconds(2)) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if calls.count >= count { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for \(count) prefetch calls; got \(calls.count)")
    }
}

private final class SequencedPrefetchRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var outcomes: [PresentationPrefetchOutcome]
    private var recordedDemands: [NeighborPrefetchDemand] = []

    init(outcomes: [PresentationPrefetchOutcome]) {
        self.outcomes = outcomes
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedDemands.count
    }

    var demands: [NeighborPrefetchDemand] {
        lock.lock()
        defer { lock.unlock() }
        return recordedDemands
    }

    func record(
        asset _: ImageAsset,
        demand: NeighborPrefetchDemand
    ) -> PresentationPrefetchOutcome {
        lock.lock()
        defer { lock.unlock() }
        recordedDemands.append(demand)
        return outcomes.isEmpty ? .failed : outcomes.removeFirst()
    }

    func waitForCalls(_ count: Int, timeout: Duration = .seconds(2)) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while callCount < count, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        if callCount < count {
            Issue.record("Timed out waiting for \(count) sequenced prefetch calls; got \(callCount)")
        }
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
