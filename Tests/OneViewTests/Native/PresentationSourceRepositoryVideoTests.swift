@preconcurrency import AVFoundation
import Foundation
@testable import OneView
import Testing

struct PresentationSourceRepositoryVideoTests {
    @Test func neighborTransfersItsAlreadyLoadedAVAssetToTheVisibleSource() async throws {
        let url = try fixtureURL()
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 32 * 1024 * 1024,
            maximumTransientBytes: 64 * 1024 * 1024
        )
        let loader = RecordingVideoWarmSourceLoader(memoryBudget: budget)
        let repository = PresentationSourceRepository(
            videoSourceLoader: loader.load,
            resourceBudget: budget
        )
        await repository.reconcileVideoNeighborTargets(VideoNeighborTargetLease(
            ownerID: UUID(),
            revision: 1,
            targets: [url]
        ))

        let outcome = await repository.prefetch(ImageAsset(url: url), plan: .video)

        let warmedSource = try #require(await loader.lastSource)
        let warmed = await budget.snapshot()
        #expect(outcome == .admitted)
        #expect(warmed.neighborArtifacts == 0)
        #expect(warmed.artifacts == 0)
        #expect(warmed.retainedBytes == 0)

        let source = try await repository.takeVideo(url)

        #expect(source.asset === warmedSource.asset)
        #expect(await loader.count == 1)
        #expect(source.pixelSize.width > 0)
        #expect(source.duration > 0)
        #expect(source.sourceFingerprint == FileContentFingerprint.make(for: url))
        #expect(await budget.snapshot().neighborArtifacts == 0)
        #expect(await budget.snapshot().reservedBytes == 0)
    }

    @MainActor
    @Test func aWindowRecoversItsTwoVideoNeighborsAfterAnotherWindowTookTheLease() async throws {
        let directory = try temporaryVideoDirectory(fileCount: 6)
        defer { try? FileManager.default.removeItem(at: directory) }
        let catalog = (0 ..< 6).map { ImageAsset(url: directory.appendingPathComponent("\($0).mov")) }
        let loader = SyntheticVideoWarmSourceLoader()
        let repository = PresentationSourceRepository(videoSourceLoader: loader.load)
        func controller() -> NeighborPrefetchController {
            NeighborPrefetchController(
                pipeline: RasterPipeline(),
                presentationResolver: PresentationResolver(resolutionOverride: { _ in .video }),
                sourceRepository: repository
            )
        }
        let first = controller()
        let second = controller()
        func waitForTargets(_ targets: Set<URL>) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while ContinuousClock.now < deadline {
                if await Set(repository.cache.keys.map(\.url)) == targets { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(await Set(repository.cache.keys.map(\.url)) == targets)
        }
        first.prefetch(catalog: catalog, selectedIndex: 1)
        try await waitForTargets([catalog[0].url, catalog[2].url])
        second.prefetch(catalog: catalog, selectedIndex: 4)
        try await waitForTargets([catalog[3].url, catalog[5].url])
        first.prefetch(catalog: catalog, selectedIndex: 1)
        try await waitForTargets([catalog[0].url, catalog[2].url])
        #expect(await loader.count(for: catalog[0].url) == 2)
        #expect(await loader.count(for: catalog[2].url) == 2)
        withExtendedLifetime((first, second)) {}
    }

    @MainActor
    @Test func neighborTargetsBoundOpaqueWarmAssetsToTheCurrentTwoFiles() async throws {
        let directory = try temporaryVideoDirectory(fileCount: 5)
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = (0 ..< 5).map {
            directory.appendingPathComponent("\($0).mov")
        }
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024 * 1024,
            maximumTransientBytes: 64 * 1024 * 1024
        )
        let loader = SyntheticVideoWarmSourceLoader()
        let recorder = VideoPrefetchCompletionRecorder()
        let repository = PresentationSourceRepository(
            videoSourceLoader: loader.load,
            resourceBudget: budget
        )
        let controller = NeighborPrefetchController(
            memoryBudget: budget,
            reconcileVideoNeighborTargets: { lease in
                await repository.reconcileVideoNeighborTargets(lease)
            },
            resolvePlan: { _ in .video },
            prefetchAsset: { asset, plan, token in
                let outcome = await repository.prefetch(
                    asset,
                    plan: plan,
                    workToken: token
                )
                await recorder.record(asset.url, outcome: outcome)
                return outcome
            }
        )
        let catalog = urls.map { ImageAsset(url: $0) }

        controller.prefetch(catalog: catalog, selectedIndex: 2)
        try await recorder.waitUntilAdmitted([urls[1], urls[3]])
        controller.prefetch(catalog: catalog, selectedIndex: 1)
        try await recorder.waitUntilAdmitted([urls[0], urls[2]])

        let firstTargetAsset = try #require(await loader.asset(for: urls[0]))
        let secondTargetAsset = try #require(await loader.asset(for: urls[2]))
        let firstTarget = try await repository.takeVideo(urls[0])
        let secondTarget = try await repository.takeVideo(urls[2])
        #expect(firstTarget.asset === firstTargetAsset)
        #expect(secondTarget.asset === secondTargetAsset)
        #expect(await loader.count(for: urls[0]) == 1)
        #expect(await loader.count(for: urls[2]) == 1)

        _ = try await repository.takeVideo(urls[1])
        _ = try await repository.takeVideo(urls[3])
        #expect(await loader.count(for: urls[1]) == 2)
        #expect(await loader.count(for: urls[3]) == 2)
        #expect(await budget.snapshot().retainedBytes == 0)
        #expect(await budget.snapshot().artifacts == 0)
    }

    @Test func memoryPressureReleasesOpaqueWarmVideoWithoutPublishingItLate() async throws {
        let directory = try temporaryVideoDirectory(fileCount: 1)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("0.mov")
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024 * 1024,
            maximumTransientBytes: 64 * 1024 * 1024
        )
        let loader = SyntheticVideoWarmSourceLoader()
        let repository = PresentationSourceRepository(
            videoSourceLoader: loader.load,
            resourceBudget: budget
        )
        await repository.reconcileVideoNeighborTargets(VideoNeighborTargetLease(
            ownerID: UUID(),
            revision: 1,
            targets: [url]
        ))
        #expect(await repository.prefetch(ImageAsset(url: url), plan: .video) == .admitted)
        let warmedAsset = try #require(await loader.asset(for: url))

        await budget.handleMemoryPressure()
        let visible = try await repository.takeVideo(url)

        #expect(visible.asset !== warmedAsset)
        #expect(await loader.count(for: url) == 2)
        #expect(await budget.snapshot().retainedBytes == 0)
        #expect(await budget.snapshot().artifacts == 0)
    }

    @Test func warmVideoContainsAKeyedAssetAndNoPlaybackEngine() async throws {
        let directory = try temporaryVideoDirectory(fileCount: 1)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("0.mov")
        let source = try await SyntheticVideoWarmSourceLoader.makeSource(url)
        let retainedObjects = Mirror(reflecting: source).children.map(\.value)

        #expect(retainedObjects.contains { $0 is AVURLAsset })
        #expect(!retainedObjects.contains { $0 is AVPlayer })
        #expect(!retainedObjects.contains { $0 is AVPlayerItem })
    }

    @Test func warmSourceRejectsAChangedFilesystemIdentityBeforeTransfer() async throws {
        let fixture = try fixtureURL()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-video-fingerprint-\(UUID().uuidString).mov")
        try FileManager.default.copyItem(at: fixture, to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024 * 1024,
            maximumTransientBytes: 64 * 1024 * 1024
        )
        let source = try await VideoWarmSource.load(url, memoryBudget: budget)

        try Data(contentsOf: fixture).write(to: url, options: .atomic)

        #expect(throws: PresentationPreparationError.sourceChangedDuringPreparation) {
            try source.makePreparedSource(for: url)
        }
    }

    private func fixtureURL() throws -> URL {
        try #require(Bundle.module.url(
            forResource: "video-playback",
            withExtension: "mov",
            subdirectory: "Fixtures"
        ))
    }

    private func temporaryVideoDirectory(fileCount: Int) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-opaque-video-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for index in 0 ..< fileCount {
            try Data("video-\(index)".utf8).write(
                to: directory.appendingPathComponent("\(index).mov")
            )
        }
        return directory
    }
}

private actor RecordingVideoWarmSourceLoader {
    private(set) var count = 0
    private(set) var lastSource: VideoWarmSource?
    private let memoryBudget: PresentationMemoryBudget

    init(memoryBudget: PresentationMemoryBudget) {
        self.memoryBudget = memoryBudget
    }

    func load(_ url: URL, _ priority: TaskPriority) async throws -> VideoWarmSource {
        count += 1
        let source = try await VideoWarmSource.load(
            url,
            priority: priority,
            memoryBudget: memoryBudget
        )
        lastSource = source
        return source
    }
}

private actor SyntheticVideoWarmSourceLoader {
    private var counts: [URL: Int] = [:]
    private var assets: [URL: AVURLAsset] = [:]

    func load(_ url: URL, _: TaskPriority) async throws -> VideoWarmSource {
        let url = url.standardizedFileURL
        counts[url, default: 0] += 1
        let source = try await Self.makeSource(url)
        assets[url] = source.asset
        return source
    }

    func count(for url: URL) -> Int {
        counts[url.standardizedFileURL, default: 0]
    }

    func asset(for url: URL) -> AVURLAsset? {
        assets[url.standardizedFileURL]
    }

    static func makeSource(_ url: URL) async throws -> VideoWarmSource {
        let url = url.standardizedFileURL
        return VideoWarmSource(
            url: url,
            asset: AVURLAsset(url: url),
            sourceFingerprint: FileContentFingerprint.make(for: url),
            pixelSize: CGSize(width: 32, height: 18),
            duration: 1
        )
    }
}

private actor VideoPrefetchCompletionRecorder {
    private var admitted: Set<URL> = []

    func record(_ url: URL, outcome: PresentationPrefetchOutcome) {
        guard outcome == .admitted else { return }
        admitted.insert(url.standardizedFileURL)
    }

    func waitUntilAdmitted(_ urls: Set<URL>) async throws {
        let urls = Set(urls.map(\.standardizedFileURL))
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while !urls.isSubset(of: admitted), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        guard urls.isSubset(of: admitted) else {
            throw VideoPrefetchTestError.timedOut
        }
    }
}

private enum VideoPrefetchTestError: Error {
    case timedOut
}
