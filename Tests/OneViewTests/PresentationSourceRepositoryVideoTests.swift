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

        await repository.prefetch(ImageAsset(url: url), plan: .video)

        let warmedSource = try #require(await loader.lastSource)
        let warmed = await budget.snapshot()
        #expect(warmed.neighborArtifacts == 1)
        #expect(warmed.retainedBytes == warmedSource.byteCost)
        #expect(warmed.retainedBytes >= VideoWarmSource.conservativeRetainedByteCost)

        let source = try await repository.takeVideo(url)

        #expect(source.asset === warmedSource.asset)
        #expect(await loader.count == 1)
        #expect(source.pixelSize.width > 0)
        #expect(source.duration > 0)
        #expect(source.sourceFingerprint == FileContentFingerprint.make(for: url))
        #expect(await budget.snapshot().neighborArtifacts == 0)
        #expect(await budget.snapshot().reservedBytes == 0)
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
