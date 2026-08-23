import Foundation

/// Owns exactly one presentation between source preparation and its atomic
/// transfer to a session. The session sees the mountable surface while it is
/// pending, then either takes the prepared presentation or retires it once.
@MainActor
package final class PresentationCandidate {
    typealias Preparation = @MainActor () async throws -> Void
    typealias CommitPreparation = @MainActor () async throws -> Void
    typealias Commit = @MainActor () throws -> Void
    typealias Discard = @MainActor () async -> Void

    package enum State: Equatable {
        case pending
        case preparing
        case prepared
        case committing
        case committed
        case failed
        case discarded
    }

    package let asset: ImageAsset
    /// A newly created native surface can be mounted behind the committed
    /// presentation while it proves its first exact frame. A replacement that
    /// reuses the committed text engine stays in place and prepares under its
    /// own exact-frame cover instead.
    package let mountsPendingSurface: Bool
    package private(set) var state = State.pending

    package var presentation: PreparedPresentation? {
        ownedPresentation
    }

    private var ownedPresentation: PreparedPresentation?
    private let preparation: Preparation
    private let commitPreparation: CommitPreparation
    private let commitOperation: Commit
    private let discardOperation: Discard
    private var preparationFlight: (id: UUID, task: Task<Void, Error>)?
    private var discardFlight: Task<Void, Never>?
    private var commitDiscardRequested = false
    private var commitDiscardWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        asset: ImageAsset,
        presentation: PreparedPresentation,
        mountsPendingSurface: Bool = true,
        preparation: @escaping Preparation,
        commitPreparation: @escaping CommitPreparation = {},
        commit: @escaping Commit = {},
        discard: @escaping Discard
    ) {
        self.asset = asset
        self.mountsPendingSurface = mountsPendingSurface
        ownedPresentation = presentation
        self.preparation = preparation
        self.commitPreparation = commitPreparation
        commitOperation = commit
        discardOperation = discard
    }

    convenience init(
        asset: ImageAsset,
        presentation: PreparedPresentation,
        mountsPendingSurface: Bool = true,
        preparation: @escaping Preparation,
        commitPreparation: @escaping CommitPreparation = {},
        commit: @escaping Commit = {}
    ) {
        self.init(
            asset: asset,
            presentation: presentation,
            mountsPendingSurface: mountsPendingSurface,
            preparation: preparation,
            commitPreparation: commitPreparation,
            commit: commit,
            discard: { presentation.invalidate() }
        )
    }

    init(
        prepared asset: ImageAsset,
        presentation: PreparedPresentation,
        mountsPendingSurface: Bool = false,
        commitPreparation: @escaping CommitPreparation = {},
        commit: @escaping Commit = {},
        discard: @escaping Discard
    ) {
        self.asset = asset
        self.mountsPendingSurface = mountsPendingSurface
        ownedPresentation = presentation
        preparation = {}
        self.commitPreparation = commitPreparation
        commitOperation = commit
        discardOperation = discard
        state = .prepared
    }

    convenience init(
        prepared asset: ImageAsset,
        presentation: PreparedPresentation,
        mountsPendingSurface: Bool = false,
        commitPreparation: @escaping CommitPreparation = {},
        commit: @escaping Commit = {}
    ) {
        self.init(
            prepared: asset,
            presentation: presentation,
            mountsPendingSurface: mountsPendingSurface,
            commitPreparation: commitPreparation,
            commit: commit,
            discard: { presentation.invalidate() }
        )
    }

    package func prepare() async throws {
        switch state {
        case .prepared:
            return
        case .preparing:
            guard let preparationFlight else { throw CancellationError() }
            do {
                try await preparationFlight.task.value
                try acceptPreparationCompletion(id: preparationFlight.id)
            } catch {
                acceptPreparationFailure(id: preparationFlight.id)
                throw error
            }
            return
        case .pending:
            break
        case .committing, .committed, .failed, .discarded:
            throw CancellationError()
        }

        let id = UUID()
        let task = Task { @MainActor [preparation] in
            try await preparation()
        }
        preparationFlight = (id, task)
        state = .preparing
        do {
            try await task.value
            try acceptPreparationCompletion(id: id)
        } catch {
            acceptPreparationFailure(id: id)
            throw error
        }
    }

    package func commit() async throws -> PreparedPresentation {
        guard state == .prepared, let presentation = ownedPresentation else {
            throw PresentationCandidateError.notPrepared
        }
        state = .committing
        do {
            try await commitPreparation()
            try Task.checkCancellation()
            if commitDiscardRequested {
                await finishDiscardDuringCommit()
                throw CancellationError()
            }
            try commitOperation()
            ownedPresentation = nil
            state = .committed
            resumeCommitDiscardWaiters()
            return presentation
        } catch {
            if commitDiscardRequested {
                await finishDiscardDuringCommit()
            } else if state == .committing {
                state = .failed
                resumeCommitDiscardWaiters()
            }
            throw error
        }
    }

    package func discard() async {
        if let discardFlight {
            await discardFlight.value
            return
        }
        guard state != .committed, state != .discarded else { return }
        if state == .committing {
            commitDiscardRequested = true
            await withCheckedContinuation { continuation in
                commitDiscardWaiters.append(continuation)
            }
            return
        }
        let preparationTask = preparationFlight?.task
        preparationFlight = nil
        state = .discarded
        preparationTask?.cancel()
        let discardOperation = discardOperation
        let task = Task { @MainActor in
            if let preparationTask { _ = await preparationTask.result }
            await discardOperation()
        }
        discardFlight = task
        await task.value
        discardFlight = nil
        ownedPresentation = nil
    }

    private func acceptPreparationCompletion(id: UUID) throws {
        if state == .prepared { return }
        guard state == .preparing, preparationFlight?.id == id else {
            throw CancellationError()
        }
        preparationFlight = nil
        state = .prepared
    }

    private func acceptPreparationFailure(id: UUID) {
        guard state == .preparing, preparationFlight?.id == id else { return }
        preparationFlight = nil
        state = .failed
    }

    private func finishDiscardDuringCommit() async {
        guard state == .committing else { return }
        state = .discarded
        await discardOperation()
        ownedPresentation = nil
        resumeCommitDiscardWaiters()
    }

    private func resumeCommitDiscardWaiters() {
        let waiters = commitDiscardWaiters
        commitDiscardWaiters.removeAll(keepingCapacity: false)
        waiters.forEach { $0.resume() }
    }
}

enum PresentationCandidateError: Error, Equatable {
    case notPrepared
}
