import Foundation
@testable import OneView
import Testing

struct PresentationCandidateTests {
    @MainActor
    @Test func concurrentPreparationHasOneOwnerAndCommitTransfersPresentation() async throws {
        let fixture = try await CandidateFixture()
        var preparationCount = 0
        var commitCount = 0
        let candidate = PresentationCandidate(
            asset: fixture.asset,
            presentation: fixture.presentation,
            preparation: {
                preparationCount += 1
                try await Task.sleep(for: .milliseconds(20))
            },
            commit: { commitCount += 1 },
            discard: {}
        )

        async let first: Void = candidate.prepare()
        async let second: Void = candidate.prepare()
        try await first
        try await second

        #expect(preparationCount == 1)
        #expect(candidate.state == .prepared)
        #expect(candidate.presentation != nil)
        let committed = try await candidate.commit()
        #expect(committed.sharesLifecycleOwner(with: fixture.presentation))
        #expect(commitCount == 1)
        #expect(candidate.state == .committed)
        #expect(candidate.presentation == nil)
        await candidate.discard()
        #expect(commitCount == 1)
    }

    @MainActor
    @Test func discardingPendingPreparationCancelsAndRetiresItOnce() async throws {
        let fixture = try await CandidateFixture()
        var discardCount = 0
        let candidate = PresentationCandidate(
            asset: fixture.asset,
            presentation: fixture.presentation,
            preparation: {
                try await Task.sleep(for: .seconds(10))
            },
            discard: { discardCount += 1 }
        )
        let preparation = Task { try await candidate.prepare() }
        await Task.yield()

        await candidate.discard()
        _ = await preparation.result
        await candidate.discard()

        #expect(candidate.state == .discarded)
        #expect(candidate.presentation == nil)
        #expect(discardCount == 1)
        await #expect(throws: PresentationCandidateError.notPrepared) {
            try await candidate.commit()
        }
    }

    @MainActor
    @Test func failedPreparationCannotPublishItsPresentation() async throws {
        let fixture = try await CandidateFixture()
        let candidate = PresentationCandidate(
            asset: fixture.asset,
            presentation: fixture.presentation,
            preparation: { throw PresentationPreparationError.timedOut }
        )

        await #expect(throws: PresentationPreparationError.timedOut) {
            try await candidate.prepare()
        }
        #expect(candidate.state == .failed)
        await #expect(throws: PresentationCandidateError.notPrepared) {
            try await candidate.commit()
        }
        await candidate.discard()
        #expect(candidate.state == .discarded)
        #expect(fixture.session.isInvalidated)
    }

    @MainActor
    @Test func exactRasterLikeResultCanEnterAsAlreadyPrepared() async throws {
        let fixture = try await CandidateFixture()
        let candidate = PresentationCandidate(
            prepared: fixture.asset,
            presentation: fixture.presentation
        )

        #expect(candidate.state == .prepared)
        #expect(candidate.presentation != nil)
        let committed = try await candidate.commit()
        #expect(committed.sharesLifecycleOwner(with: fixture.presentation))
        await candidate.discard()
        #expect(!fixture.session.isInvalidated)
        #expect(candidate.state == .committed)
        #expect(candidate.presentation == nil)
    }

    @MainActor
    @Test func discardDuringCommitPreventsItsSynchronousPublicationAndRetiresOnce() async throws {
        let fixture = try await CandidateFixture()
        let acknowledgement = CandidateCommitGate()
        var completionCount = 0
        var discardCount = 0
        let candidate = PresentationCandidate(
            prepared: fixture.asset,
            presentation: fixture.presentation,
            commitPreparation: { try await acknowledgement.wait() },
            commit: { completionCount += 1 },
            discard: { discardCount += 1 }
        )
        let commit = Task { try await candidate.commit() }
        await acknowledgement.waitUntilRequested()

        // discard() registers synchronously on this actor before the queued release can run.
        let release = Task { acknowledgement.release() }
        await candidate.discard()

        await #expect(throws: CancellationError.self) {
            try await commit.value
        }
        await release.value
        #expect(candidate.state == .discarded)
        #expect(candidate.presentation == nil)
        #expect(completionCount == 0)
        #expect(discardCount == 1)
    }
}

/// A playback session gives each candidate its own lifecycle without initializing Quick Look.
@MainActor
private struct CandidateFixture {
    let asset: ImageAsset
    let presentation: PreparedPresentation
    let session = RasterPlaybackSession(autoplay: false)

    init() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-candidate-\(UUID().uuidString).png")
        let decode = try await SuccessfulDecoder().decode(url, frameIndex: 0, maxPixelSize: 2)
        asset = ImageAsset(url: url)
        presentation = .raster(RasterPresentation(decode: decode, playbackSession: session))
    }
}

@MainActor
private final class CandidateCommitGate {
    private var requested = false
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private var requestContinuations: [CheckedContinuation<Void, Never>] = []

    func wait() async throws {
        requested = true
        requestContinuations.forEach { $0.resume() }
        requestContinuations.removeAll(keepingCapacity: false)
        await withCheckedContinuation { releaseContinuation = $0 }
        try Task.checkCancellation()
    }

    func waitUntilRequested() async {
        if requested { return }
        await withCheckedContinuation { requestContinuations.append($0) }
    }

    func release() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}
