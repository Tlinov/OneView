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
            prefetchAsset: { asset, _, demand in
                recorder.record(asset: asset, demand: demand)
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
            prefetchAsset: { asset, _, demand in
                recorder.record(asset: asset, demand: demand)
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
            prefetchAsset: { asset, _, demand in
                recorder.record(asset: asset, demand: demand)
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
            prefetchAsset: { asset, _, demand in
                recorder.record(asset: asset, demand: demand)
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
