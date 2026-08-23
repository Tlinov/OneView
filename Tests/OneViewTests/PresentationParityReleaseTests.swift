import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing

@Suite(
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["ONEVIEW_PRESENTATION_PARITY"] == "1")
)
struct PresentationParityReleaseTests {
    @MainActor
    @Test("Six real format engines have the same main and embedded contract")
    func recordsActualMainAndEmbeddingParity() async throws {
        let environment = ProcessInfo.processInfo.environment
        let output = URL(fileURLWithPath: environment["ONEVIEW_PRESENTATION_PARITY_OUTPUT"]
            ?? FileManager.default.currentDirectoryPath
            + "/Build/Benchmarks/presentation-parity-latest.json")
        let corpus = try PresentationParityCorpus()
        defer { corpus.remove() }

        let main = try await runViewerModelLane(corpus.fixtures)
        let embedded = try await runEmbeddedSessionLane(corpus.fixtures)
        let receipt = try PresentationParityReceipt(
            schemaVersion: PresentationParityReceipt.currentSchemaVersion,
            identity: .current(corpusHash: corpus.contentHash),
            environment: PresentationParityEnvironment(
                generatedAt: ISO8601DateFormatter().string(from: Date()),
                hardwareModel: BenchmarkEnvironmentProbe.hardwareModel,
                operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString
            ),
            lanes: [main, embedded]
        )
        try receipt.write(to: output)
        print("Presentation parity receipt: \(output.path)")
    }
}

private extension PresentationParityReleaseTests {
    @MainActor
    func runViewerModelLane(
        _ fixtures: [PresentationParityFixture]
    ) async throws -> PresentationParityLaneReceipt {
        let memoryBudget = PresentationMemoryBudget(
            maximumRetainedBytes: 128 * 1024 * 1024,
            maximumTransientBytes: 1024 * 1024 * 1024
        )
        let repository = PresentationSourceRepository(resourceBudget: memoryBudget)
        let factory = PresentationCandidateFactory(sourceRepository: repository)
        let viewer = ViewerModel(
            sourceRepository: repository,
            candidateFactory: factory
        )
        viewer.requirePresentationMountReceipts()
        let harness = PresentationParityWindowHarness()
        let recorder = ViewerParityRecorder(viewer: viewer, harness: harness)
        defer {
            recorder.cancelObservation()
            if case let .presented(_, presentation) = viewer.state {
                presentation.invalidate()
            }
            harness.close()
        }

        var observations: [PresentationParityObservation] = []
        for fixture in fixtures {
            recorder.begin(fixture)
            viewer.open(fixture.url)
            try await recorder.waitForHandoff(of: fixture.url)
            try observations.append(recorder.finish(fixture))
        }
        return PresentationParityLaneReceipt(
            lane: .viewerModel,
            observations: observations,
            maximumCommittedCount: recorder.maximumCommittedCount,
            maximumPendingCount: recorder.maximumPendingCount
        )
    }

    @MainActor
    func runEmbeddedSessionLane(
        _ fixtures: [PresentationParityFixture]
    ) async throws -> PresentationParityLaneReceipt {
        let memoryBudget = PresentationMemoryBudget(
            maximumRetainedBytes: 128 * 1024 * 1024,
            maximumTransientBytes: 1024 * 1024 * 1024
        )
        let repository = PresentationSourceRepository(resourceBudget: memoryBudget)
        let factory = PresentationCandidateFactory(sourceRepository: repository)
        let harness = PresentationParityWindowHarness()
        let holder = EmbeddedSessionHolder()
        let recorder = EmbeddedParityRecorder(holder: holder, harness: harness)
        let session = EmbeddedPresentationSession(
            factory: factory,
            stageChanged: { presentation in recorder.stage(presentation) },
            didCommit: { asset, presentation in
                recorder.commit(asset: asset, presentation: presentation)
            }
        )
        holder.session = session
        defer {
            session.retireCommitted()
            harness.close()
        }

        var observations: [PresentationParityObservation] = []
        for fixture in fixtures {
            recorder.begin(fixture)
            var options = PresentationCandidateOptions()
            options.rasterMaxPixelSize = 2048
            options.autoplayAnimations = false
            options.autoplayVideos = false
            options.svgScriptPolicy = .disabled
            options.textAllowsEditing = false
            options.textViewportMemory = TextDocumentViewportMemory()
            try await session.replace(
                with: ImageAsset(url: fixture.url),
                options: options
            )
            try observations.append(recorder.finish(fixture))
        }
        return PresentationParityLaneReceipt(
            lane: .embeddedSession,
            observations: observations,
            maximumCommittedCount: recorder.maximumCommittedCount,
            maximumPendingCount: recorder.maximumPendingCount
        )
    }
}
