import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing

struct EmbeddedPresentationSessionTests {
    @MainActor
    @Test func committedPresentationRemainsExactWhileReplacementIsPending() async throws {
        let gate = CandidatePreparationGate()
        let recorder = CandidateSessionRecorder()
        let factory = fixtureFactory(
            preparationGates: ["second": gate],
            recorder: recorder
        )
        let session = EmbeddedPresentationSession(
            factory: factory,
            didCommit: { asset, _ in recorder.committed.append(asset.name) }
        )
        let first = fixtureAsset("first")
        let second = fixtureAsset("second")

        try await session.replace(with: first, options: PresentationCandidateOptions())
        let replacement = Task {
            try await session.replace(with: second, options: PresentationCandidateOptions())
        }
        try await waitUntil { session.snapshot.pendingCount == 1 }

        #expect(session.committed?.asset == first)
        #expect(session.snapshot.committedCount == 1)
        #expect(session.snapshot.pendingCount == 1)
        #expect(recorder.committed == ["first"])

        await gate.release()
        try await replacement.value
        #expect(session.committed?.asset == second)
        #expect(session.snapshot == .init(
            committedCount: 1,
            pendingCount: 0,
            epoch: 2
        ))
        #expect(recorder.committed == ["first", "second"])
    }

    @MainActor
    @Test func rapidReplacementCancelsIntermediateCandidateAndCommitsLatestOnly() async throws {
        let preparationGate = CandidatePreparationGate()
        let discardGate = CandidatePreparationGate()
        let recorder = CandidateSessionRecorder()
        let factory = fixtureFactory(
            preparationGates: ["middle": preparationGate],
            discardGates: ["middle": discardGate],
            recorder: recorder
        )
        let session = EmbeddedPresentationSession(
            factory: factory,
            didCommit: { asset, _ in recorder.committed.append(asset.name) }
        )
        let first = fixtureAsset("first")
        let middle = fixtureAsset("middle")
        let latest = fixtureAsset("latest")

        try await session.replace(with: first, options: PresentationCandidateOptions())
        let middleReplacement = Task {
            try await session.replace(with: middle, options: PresentationCandidateOptions())
        }
        try await waitUntil { session.pending?.asset == middle }
        let latestReplacement = Task {
            try await session.replace(with: latest, options: PresentationCandidateOptions())
        }

        try await waitUntil { recorder.retirementStarted == ["middle"] }
        #expect(!recorder.requested.contains("latest"))
        #expect(recorder.maximumPendingEngineCount == 1)
        await discardGate.release()
        _ = await middleReplacement.result
        try await latestReplacement.value

        #expect(recorder.committed == ["first", "latest"])
        #expect(recorder.discarded == ["middle"])
        #expect(session.committed?.asset == latest)
        #expect(session.snapshot.committedCount == 1)
        #expect(session.snapshot.pendingCount == 0)
        #expect(recorder.maximumPendingEngineCount == 1)
    }

    @MainActor
    @Test func staleWaiterDoesNotBuildAfterTheRetirementBarrierOpens() async throws {
        let preparationGate = CandidatePreparationGate()
        let discardGate = CandidatePreparationGate()
        let recorder = CandidateSessionRecorder()
        let factory = fixtureFactory(
            preparationGates: ["pending": preparationGate],
            discardGates: ["pending": discardGate],
            recorder: recorder
        )
        let session = EmbeddedPresentationSession(factory: factory)

        try await session.replace(
            with: fixtureAsset("first"),
            options: PresentationCandidateOptions()
        )
        let pending = Task {
            try await session.replace(
                with: fixtureAsset("pending"),
                options: PresentationCandidateOptions()
            )
        }
        try await waitUntil { session.pending?.asset.name == "pending" }
        let superseded = Task {
            try await session.replace(
                with: fixtureAsset("superseded"),
                options: PresentationCandidateOptions()
            )
        }
        try await waitUntil { recorder.retirementStarted == ["pending"] }
        let latest = Task {
            try await session.replace(
                with: fixtureAsset("latest"),
                options: PresentationCandidateOptions()
            )
        }
        try await waitUntil { session.epoch == 4 }

        #expect(recorder.requested == ["first", "pending"])
        await discardGate.release()
        _ = await pending.result
        _ = await superseded.result
        try await latest.value

        #expect(recorder.requested == ["first", "pending", "latest"])
        #expect(session.committed?.asset.name == "latest")
        #expect(recorder.maximumPendingEngineCount == 1)
    }

    @MainActor
    @Test func mainAndEmbeddingRouteEveryRequestThroughTheirInjectedFactory() async throws {
        let requestNames = ["one", "two", "three", "four", "five", "six"]
        let recorder = CandidateSessionRecorder()
        let factory = fixtureFactory(recorder: recorder)
        let viewer = ViewerModel(candidateFactory: factory)

        for requestName in requestNames {
            let asset = fixtureAsset("main-\(requestName)")
            viewer.open(asset.url)
            try await waitUntil { viewerShows(asset.url, in: viewer) }
        }

        let controller = OneViewContentController(
            mode: .read,
            candidateFactory: factory
        )
        _ = controller.view
        for requestName in requestNames {
            let asset = fixtureAsset("embedded-\(requestName)")
            controller.setFileURL(asset.url)
            try await waitUntil { controller.state == .ready(asset.url) }
        }

        #expect(recorder.requested == requestNames.map { "main-\($0)" }
            + requestNames.map { "embedded-\($0)" })
        #expect(recorder.progressivePolicies == Array(repeating: true, count: 6)
            + Array(repeating: false, count: 6))
    }

    @MainActor
    @Test func viewerRetirementBarrierSurvivesCancellationOfTheWaitingLoad() async throws {
        let preparationGate = CandidatePreparationGate()
        let discardGate = CandidatePreparationGate()
        let recorder = CandidateSessionRecorder()
        let factory = fixtureFactory(
            preparationGates: ["pending": preparationGate],
            discardGates: ["pending": discardGate],
            recorder: recorder
        )
        let viewer = ViewerModel(candidateFactory: factory)
        let first = fixtureAsset("first")
        let pending = fixtureAsset("pending")
        let superseded = fixtureAsset("superseded")
        let latest = fixtureAsset("latest")

        viewer.open(first.url)
        try await waitUntil { viewerShows(first.url, in: viewer) }
        viewer.open(pending.url)
        try await waitUntil { viewer.pendingCandidate?.asset == pending }
        viewer.open(superseded.url)
        try await waitUntil { recorder.retirementStarted.contains("pending") }
        viewer.open(latest.url)

        #expect(!recorder.requested.contains("superseded"))
        #expect(!recorder.requested.contains("latest"))
        #expect(recorder.maximumPendingEngineCount == 1)
        await discardGate.release()
        try await waitUntil { viewerShows(latest.url, in: viewer) }

        #expect(recorder.requested == ["first", "pending", "latest"])
        #expect(recorder.maximumPendingEngineCount == 1)
    }
}

extension EmbeddedPresentationSessionTests {
    @MainActor
    @Test func sameURLReloadUsesANewMountIdentityAndCompletesItsHandoff() async throws {
        var playbackSessions: [RasterPlaybackSession] = []
        let image = try #require(onePixelImage())
        let factory = PresentationCandidateFactory(buildOverride: { asset, _ in
            let playback = RasterPlaybackSession(autoplay: true)
            playbackSessions.append(playback)
            let decode = RasterDecode(
                image: image,
                sourceGeometry: .pixels(CGSize(width: 1, height: 1)),
                formatName: "fixture",
                frameIndex: 0,
                frameCount: 2,
                frameDuration: 60,
                temporalModel: .animation(.init(count: 2))
            )
            playback.accept(decode.frame)
            return PresentationCandidate(
                prepared: asset,
                presentation: .raster(RasterPresentation(
                    decode: decode,
                    playbackSession: playback
                ))
            )
        })
        let viewer = ViewerModel(candidateFactory: factory)
        viewer.requirePresentationMountReceipts()
        let url = fixtureAsset("reload").url

        viewer.open(url)
        try await waitUntil { viewer.pendingCandidate?.state == .committed }
        let first = try #require(presentedFixture(in: viewer))
        viewer.presentationDidMount(asset: first.asset, presentation: first.presentation)
        #expect(viewer.pendingCandidate == nil)
        #expect(!playbackSessions[0].isInvalidated)

        viewer.open(url)
        try await waitUntil {
            viewer.pendingCandidate?.state == .committed
                && presentedFixture(in: viewer)?.asset.presentationSessionID
                != first.asset.presentationSessionID
        }
        let reloaded = try #require(presentedFixture(in: viewer))
        #expect(!playbackSessions[0].isInvalidated)
        viewer.presentationDidMount(asset: reloaded.asset, presentation: reloaded.presentation)

        #expect(reloaded.asset.presentationSessionID != first.asset.presentationSessionID)
        #expect(!playbackSessions[0].isInvalidated)
        #expect(viewer.pendingCandidate == nil)
        #expect(viewer.presentationHandoff == nil)
        #expect(playbackSessions.count == 2)
        try await waitUntil { playbackSessions[0].isInvalidated }
        playbackSessions.forEach { $0.invalidate() }
    }

    @MainActor
    private func fixtureFactory(
        preparationGates: [String: CandidatePreparationGate] = [:],
        discardGates: [String: CandidatePreparationGate] = [:],
        recorder: CandidateSessionRecorder
    ) -> PresentationCandidateFactory {
        PresentationCandidateFactory(buildOverride: { asset, options in
            recorder.requested.append(asset.name)
            recorder.progressivePolicies.append(options.rasterAllowsProgressivePreview)
            recorder.pendingEngineCount += 1
            recorder.maximumPendingEngineCount = max(
                recorder.maximumPendingEngineCount,
                recorder.pendingEngineCount
            )
            let controller = SystemPreviewController(url: asset.url, autoplay: false)
            let presentation = PreparedPresentation.systemPreview(controller)
            return PresentationCandidate(
                asset: asset,
                presentation: presentation,
                preparation: {
                    if let gate = preparationGates[asset.name] { try await gate.wait() }
                },
                commit: {
                    recorder.pendingEngineCount -= 1
                },
                discard: {
                    recorder.retirementStarted.append(asset.name)
                    if let gate = discardGates[asset.name] { try? await gate.wait() }
                    recorder.discarded.append(asset.name)
                    recorder.pendingEngineCount -= 1
                    controller.invalidate()
                }
            )
        })
    }

    private func fixtureAsset(_ name: String) -> ImageAsset {
        ImageAsset(url: FileManager.default.temporaryDirectory
            .appendingPathComponent(name))
    }

    private func onePixelImage() -> CGImage? {
        let context = CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        context?.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context?.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return context?.makeImage()
    }

    @MainActor
    private func viewerShows(_ url: URL, in viewer: ViewerModel) -> Bool {
        guard case let .presented(asset, _) = viewer.state else { return false }
        return asset.url == url
    }

    @MainActor
    private func presentedFixture(
        in viewer: ViewerModel
    ) -> (asset: ImageAsset, presentation: PreparedPresentation)? {
        guard case let .presented(asset, presentation) = viewer.state else { return nil }
        return (asset, presentation)
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(2),
        _ condition: () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("Timed out waiting for embedded session state")
    }
}

@MainActor
private final class CandidateSessionRecorder {
    var requested: [String] = []
    var committed: [String] = []
    var discarded: [String] = []
    var retirementStarted: [String] = []
    var progressivePolicies: [Bool] = []
    var pendingEngineCount = 0
    var maximumPendingEngineCount = 0
}

private actor CandidatePreparationGate {
    private var isReleased = false

    func wait() async throws {
        while !isReleased {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func release() {
        isReleased = true
    }
}
