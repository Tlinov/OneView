import Foundation
@testable import OneView
import Testing

struct PresentationCandidateTests {
    @MainActor
    @Test func concurrentPreparationHasOneOwnerAndCommitTransfersPresentation() async throws {
        let fixture = fixturePresentation()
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
        let fixture = fixturePresentation()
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
    @Test func failedPreparationCannotPublishItsPresentation() async {
        let fixture = fixturePresentation()
        let candidate = PresentationCandidate(
            asset: fixture.asset,
            presentation: fixture.presentation,
            preparation: { throw PresentationPreparationError.timedOut },
            discard: {}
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
    }

    @MainActor
    @Test func exactRasterLikeResultCanEnterAsAlreadyPrepared() async throws {
        let fixture = fixturePresentation()
        let candidate = PresentationCandidate(
            prepared: fixture.asset,
            presentation: fixture.presentation
        )

        #expect(candidate.state == .prepared)
        #expect(candidate.presentation != nil)
        _ = try await candidate.commit()
        #expect(candidate.state == .committed)
        #expect(candidate.presentation == nil)
    }

    @MainActor
    @Test func discardDuringCommitPreventsItsSynchronousPublicationAndRetiresOnce() async throws {
        let fixture = fixturePresentation()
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

        let discard = Task { await candidate.discard() }
        await Task.yield()
        acknowledgement.release()

        await #expect(throws: CancellationError.self) {
            try await commit.value
        }
        await discard.value
        #expect(candidate.state == .discarded)
        #expect(candidate.presentation == nil)
        #expect(completionCount == 0)
        #expect(discardCount == 1)
    }

    @MainActor
    private func fixturePresentation() -> (
        asset: ImageAsset,
        presentation: PreparedPresentation
    ) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-candidate-\(UUID().uuidString).preview")
        let controller = SystemPreviewController(url: url, autoplay: false)
        return (ImageAsset(url: url), .systemPreview(controller))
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
