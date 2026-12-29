import Foundation

/// Owns the interactive lifecycle of one embedded surface. At every instant it
/// retains at most one exact committed presentation and one candidate. Epochs
/// make a late preparation incapable of replacing a newer request.
@MainActor
final class EmbeddedPresentationSession {
    struct Snapshot: Equatable {
        let committedCount: Int
        let pendingCount: Int
        let epoch: UInt64
    }

    typealias StageChanged = @MainActor (PreparedPresentation?) -> Void
    typealias DidCommit = @MainActor (ImageAsset, PreparedPresentation) -> Void
    typealias DidFail = @MainActor (ImageAsset, Error) -> Void

    private let factory: PresentationCandidateFactory
    private let stageChanged: StageChanged
    private let didCommit: DidCommit
    private let didFail: DidFail
    private let retirement = PresentationRetirementBarrier()

    private(set) var committed: (asset: ImageAsset, presentation: PreparedPresentation)?
    private(set) var pending: PresentationCandidate?
    private(set) var epoch: UInt64 = 0
    private(set) var strandedDocument: EditableTextDocument?

    func releaseRecoveredDocument(_ document: EditableTextDocument) {
        if strandedDocument === document { strandedDocument = nil }
    }

    func settleDetachedWrite() async -> Bool {
        guard let document = strandedDocument else { return true }
        if await document.awaitActiveSave() { releaseRecoveredDocument(document) }
        return strandedDocument == nil
    }

    init(
        factory: PresentationCandidateFactory,
        stageChanged: @escaping StageChanged = { _ in },
        didCommit: @escaping DidCommit = { _, _ in },
        didFail: @escaping DidFail = { _, _ in }
    ) {
        self.factory = factory
        self.stageChanged = stageChanged
        self.didCommit = didCommit
        self.didFail = didFail
    }

    var snapshot: Snapshot {
        Snapshot(
            committedCount: committed == nil ? 0 : 1,
            pendingCount: pending == nil ? 0 : 1,
            epoch: epoch
        )
    }

    var currentTextPresentation: TextPresentationController? {
        guard case let .text(controller) = committed?.presentation else { return nil }
        return controller
    }

    func replace(
        with asset: ImageAsset,
        options requestedOptions: PresentationCandidateOptions
    ) async throws {
        epoch &+= 1
        let requestEpoch = epoch
        await retirePending()
        guard requestEpoch == epoch, !Task.isCancelled else {
            throw CancellationError()
        }

        var options = requestedOptions
        options.sessionFailure = { [weak self] presentation, error in
            self?.handleSessionFailure(presentation, error: error)
        }
        if case let .text(controller) = committed?.presentation {
            options.textPresentation = controller
        }

        let candidate = try await factory.makeCandidate(for: asset, options: options)
        guard requestEpoch == epoch, !Task.isCancelled else {
            await retire(candidate)
            throw CancellationError()
        }

        pending = candidate
        stageChanged(candidate.mountsPendingSurface ? candidate.presentation : nil)
        do {
            try await candidate.prepare()
            guard requestEpoch == epoch, pending === candidate, !Task.isCancelled else {
                await retire(candidate)
                throw CancellationError()
            }

            let presentation = try await candidate.commit()
            let previous = committed?.presentation
            committed = (asset, presentation)
            didCommit(asset, presentation)
            pending = nil
            stageChanged(nil)
            if let previous, !previous.sharesLifecycleOwner(with: presentation) {
                previous.invalidate()
            }
        } catch {
            await retire(candidate)
            throw error
        }
    }

    func cancelPending() async {
        epoch &+= 1
        await retirePending()
    }

    func retireCommitted() {
        guard let committed else { return }
        self.committed = nil
        committed.presentation.invalidate()
    }

    func clear() async {
        epoch &+= 1
        let clearEpoch = epoch
        await retirePending()
        guard epoch == clearEpoch, !Task.isCancelled else { return }
        retireCommitted()
    }

    func suspend() async {
        epoch &+= 1
        let suspendEpoch = epoch
        await retirePending()
        guard epoch == suspendEpoch, !Task.isCancelled else { return }
        switch committed?.presentation {
        case let .raster(presentation):
            presentation.playbackSession.setPlaying(false)
        case let .svg(presentation):
            presentation.pause()
        case let .video(presentation):
            presentation.pause()
        case let .pdf(presentation):
            presentation.saveReadingPosition()
        case .text, .systemPreview, nil:
            break
        }
    }
}

private extension EmbeddedPresentationSession {
    func retirePending() async {
        guard let pending else {
            stageChanged(nil)
            await retirement.wait()
            return
        }
        await retire(pending)
    }

    func retire(_ candidate: PresentationCandidate) async {
        if pending === candidate {
            pending = nil
            stageChanged(nil)
        }
        await retirement.retire(candidate).value
    }

    func handleSessionFailure(
        _ presentation: PreparedPresentation,
        error: Error
    ) {
        guard let current = committed,
              current.presentation.sharesLifecycleOwner(with: presentation)
        else { return }
        if let document = currentTextPresentation?.document, document.saveState != .saved {
            strandedDocument = document
            Task { [weak self] in _ = await self?.settleDetachedWrite() }
        }
        committed = nil
        didFail(current.asset, error)
        current.presentation.invalidate()
    }
}
