import AppKit
import Foundation

/// Owns the one native text engine used by a text browsing session.
///
/// `document` is the exact model currently visible through `surface`.
/// `preparedReplacement` is the only candidate allowed to exist beside it.
/// A candidate can become active only after the bridge and WebKit compositor
/// prove the same revision; cancellation rolls the visible editor back before
/// the candidate is forgotten.
@MainActor
package final class TextPresentationController: ObservableObject {
    typealias SessionFailureHandler = @MainActor (Error) -> Void

    @Published package private(set) var document: EditableTextDocument?
    @Published package internal(set) var viewMode: TextDocumentViewMode = .automatic
    var viewModeRequest: UInt64 = 0
    let surface: TextDocumentPresentationSurface

    var acceptsUserEdits: Bool {
        document != nil
            && !isInvalidated
            && requestedAllowsEditing
            && !editTransitionIsActive
    }

    private struct PreparedReplacement {
        let document: EditableTextDocument
        let candidate: TextDocumentBridgeCandidate
        let allowsEditing: Bool
    }

    private struct PreparationFlight {
        let id: UUID
        let task: Task<TextDocumentBridgeCandidate, Error>
    }

    private var preparedReplacement: PreparedReplacement?
    private var preparationFlight: PreparationFlight?
    private var sessionFailureHandler: SessionFailureHandler?
    private var terminalSessionFailure: Error?
    private var currentBehavior = TextDocumentSurfaceBehavior.staging
    private var requestedAllowsEditing = true
    private var leavingDocument = false
    private var mutationOwner: UUID?
    private var editTransitionIsActive: Bool {
        leavingDocument || mutationOwner != nil
    }

    private var rendererUpdateWasDeferred = false
    private var sourceSyncTask: Task<Void, Never>?
    private var sourceSyncRevision: UInt64 = 0
    private var syncingDocumentRevision: Int?
    var formattingTasks: [UUID: Task<Void, Never>] = [:]
    var formattingTail: Task<Void, Never>?
    var formattingTailID: UUID?
    private var isInvalidated = false

    init(
        viewportMemory: TextDocumentViewportMemory = TextDocumentViewportMemory(),
        frameProbe: WebKitFrameProbe = WebKitFrameProbe(),
        readinessPolicy: TextPresentationReadinessPolicy = .production,
        readinessClock: PresentationReadinessClock = .continuous,
        firstFrameProof: TextDocumentPresentationSurface.FirstFrameProof? = nil,
        referenceNavigator: DocumentReferenceNavigator = DocumentReferenceNavigator(),
        shellProvider: @escaping () throws -> String = TextDocumentHTML.shell,
        webEnvironment: TextDocumentWebEnvironment = TextDocumentWebEnvironment(),
        failureReporter: @escaping PresentationFailureReporter = PresentationInstrumentation
            .recordFailure
    ) {
        document = nil
        surface = TextDocumentPresentationSurface(
            viewportMemory: viewportMemory,
            frameProbe: frameProbe,
            readinessPolicy: readinessPolicy,
            readinessClock: readinessClock,
            firstFrameProof: firstFrameProof,
            referenceNavigator: referenceNavigator,
            shellProvider: shellProvider,
            webEnvironment: webEnvironment,
            failureReporter: failureReporter
        )
        surface.onRuntimeFailure { [weak self] error in
            self?.reportTerminalFailure(error)
        }
    }

    func hasPrepared(_ document: EditableTextDocument) -> Bool {
        preparedReplacement?.document === document
    }

    func onSessionFailure(_ handler: @escaping SessionFailureHandler) {
        sessionFailureHandler = handler
        if let terminalSessionFailure { handler(terminalSessionFailure) }
    }

    func prepareReplacement(
        _ nextDocument: EditableTextDocument,
        allowsEditing: Bool = true,
        viewMode: TextDocumentViewMode = .automatic
    ) async throws {
        guard !isInvalidated else { throw CancellationError() }
        if let terminalSessionFailure { throw terminalSessionFailure }
        if preparedReplacement?.document === nextDocument { return }

        await discardPreparedReplacement()
        if let terminalSessionFailure { throw terminalSessionFailure }
        try Task.checkCancellation()

        let update = TextDocumentSurfaceUpdate(
            nextDocument,
            allowsEditing: allowsEditing,
            viewMode: viewMode
        )
        let flightID = UUID()
        let protectsCommittedFrame = document != nil
        let task = Task { @MainActor [surface] in
            try await surface.prepareCandidate(
                update,
                protectsCommittedFrame: protectsCommittedFrame
            )
        }
        preparationFlight = PreparationFlight(id: flightID, task: task)
        do {
            let candidate = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard !isInvalidated else {
                surface.retireCover()
                throw CancellationError()
            }
            do {
                try Task.checkCancellation()
                guard preparationFlight?.id == flightID else {
                    throw CancellationError()
                }
            } catch {
                try await TextCandidateOwnershipHandoff.reject(
                    candidate,
                    because: error,
                    rollback: surface.rollbackCandidate
                )
            }
            // Validation and ownership publication share one uninterrupted
            // MainActor turn.
            preparationFlight = nil
            preparedReplacement = PreparedReplacement(
                document: nextDocument,
                candidate: candidate,
                allowsEditing: allowsEditing
            )
        } catch {
            if preparationFlight?.id == flightID { preparationFlight = nil }
            if case TextDocumentBridgeError.failed(code: "rollback_failed") = error {
                reportTerminalFailure(error)
            }
            throw error
        }
    }

    /// Obtains the bounded bridge receipt without advancing the native model.
    /// The exact A cover and `document` remain owned until completion.
    func acknowledgePreparedReplacement(_ nextDocument: EditableTextDocument) async throws {
        if let terminalSessionFailure { throw terminalSessionFailure }
        guard let replacement = preparedReplacement,
              replacement.document === nextDocument,
              !isInvalidated
        else {
            throw TextDocumentBridgeError.failed(code: "commit_candidate_mismatch")
        }
        do {
            try await surface.acknowledgeCandidate(replacement.candidate)
        } catch {
            if preparedReplacement?.document === nextDocument {
                preparedReplacement = nil
            }
            if case TextDocumentBridgeError.failed(code: "rollback_failed") = error {
                reportTerminalFailure(error)
            }
            throw error
        }
    }

    /// Publishes the exact document and removes its cover without suspension.
    /// `PresentationCandidate` calls this only after acknowledgement and its
    /// final cancellation check have both succeeded.
    func completePreparedReplacement(_ nextDocument: EditableTextDocument) throws {
        if let terminalSessionFailure { throw terminalSessionFailure }
        guard let replacement = preparedReplacement,
              replacement.document === nextDocument,
              !isInvalidated
        else {
            throw TextDocumentBridgeError.failed(code: "commit_candidate_mismatch")
        }
        requestedAllowsEditing = replacement.allowsEditing
        leavingDocument = false
        mutationOwner = nil
        rendererUpdateWasDeferred = false
        viewMode = replacement.candidate.document.viewMode
        document = nextDocument
        preparedReplacement = nil
        surface.completeCandidate(
            replacement.candidate,
            behavior: currentBehavior
        )
    }

    func commitPreparedReplacement(_ nextDocument: EditableTextDocument) async throws {
        do {
            try await acknowledgePreparedReplacement(nextDocument)
            try Task.checkCancellation()
            try completePreparedReplacement(nextDocument)
        } catch {
            if preparedReplacement?.document === nextDocument {
                await discardPreparedReplacement()
            }
            throw error
        }
    }

    func discardPreparedReplacement() async {
        if let preparationFlight {
            preparationFlight.task.cancel()
            _ = await preparationFlight.task.result
            if self.preparationFlight?.id == preparationFlight.id {
                self.preparationFlight = nil
            }
        }
        guard let replacement = preparedReplacement else { return }
        preparedReplacement = nil
        do {
            try await Task { @MainActor [surface] in
                try await surface.rollbackCandidate(replacement.candidate)
            }.value
        } catch {
            surface.retireCover()
            reportTerminalFailure(TextDocumentBridgeError.failed(code: "rollback_failed"))
        }
    }

    func update(behavior: TextDocumentSurfaceBehavior) {
        update(allowsEditing: true, behavior: behavior)
    }

    func update(allowsEditing: Bool, behavior: TextDocumentSurfaceBehavior) {
        requestedAllowsEditing = allowsEditing
        currentBehavior = behavior
        applyActiveDocumentUpdate()
    }

    package func beginEditTransition() {
        guard document != nil, !isInvalidated else { return }
        cancelFormattingCommands()
        sourceSyncRevision &+= 1
        if sourceSyncTask != nil { rendererUpdateWasDeferred = true }
        sourceSyncTask?.cancel()
        sourceSyncTask = nil
        leavingDocument = true
        applyActiveDocumentUpdate()
    }

    package func endEditTransition(allowsEditing: Bool) {
        requestedAllowsEditing = allowsEditing
        leavingDocument = false
        applyActiveDocumentUpdate()
    }

    private func applyActiveDocumentUpdate() {
        guard let document, !isInvalidated else { return }
        let allowsEditing = requestedAllowsEditing && !editTransitionIsActive
        let behavior = currentBehavior
        let update = TextDocumentSurfaceUpdate(
            document,
            allowsEditing: allowsEditing,
            viewMode: viewMode
        )
        let requiresRendererUpdate = surface.updateActive(
            update,
            behavior: behavior
        )
        if editTransitionIsActive {
            rendererUpdateWasDeferred = rendererUpdateWasDeferred || requiresRendererUpdate
            return
        }
        guard requiresRendererUpdate || rendererUpdateWasDeferred else { return }
        rendererUpdateWasDeferred = false
        if sourceSyncTask != nil, syncingDocumentRevision == document.sourceRevision { return }
        syncingDocumentRevision = document.sourceRevision
        sourceSyncRevision &+= 1
        let revision = sourceSyncRevision
        sourceSyncTask?.cancel()
        sourceSyncTask = Task { @MainActor [weak self, weak document] in
            guard let self, let document else { return }
            defer {
                if sourceSyncRevision == revision { sourceSyncTask = nil }
            }
            do {
                try await prepareReplacement(
                    document,
                    allowsEditing: allowsEditing,
                    viewMode: viewMode
                )
                try Task.checkCancellation()
                guard sourceSyncRevision == revision else {
                    await discardPreparedReplacement()
                    return
                }
                try await commitPreparedReplacement(document)
                _ = surface.updateActive(
                    TextDocumentSurfaceUpdate(
                        document,
                        allowsEditing: allowsEditing,
                        viewMode: viewMode
                    ),
                    behavior: behavior
                )
            } catch {
                guard !Task.isCancelled, sourceSyncRevision == revision else { return }
                reportTerminalFailure(error)
            }
        }
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        cancelFormattingCommands()
        preparationFlight?.task.cancel()
        sourceSyncTask?.cancel()
        sourceSyncTask = nil
        preparationFlight = nil
        preparedReplacement = nil
        surface.invalidate()
    }
}

package extension TextPresentationController {
    func synchronizeActiveEdits(freezing: Bool = false) async -> Bool {
        guard let document, !isInvalidated, freezing || !editTransitionIsActive else { return false }
        if let sourceSyncTask {
            await sourceSyncTask.value
            guard !isInvalidated, terminalSessionFailure == nil else { return false }
        }
        let synchronized = await surface.synchronizeActiveSource(
            freezing: freezing
        )
        guard !isInvalidated, self.document === document else { return false }
        // The final source and edit lock come from one WebKit turn. Keep the
        // editor sealed through the write and any recovery choice.
        if freezing, synchronized, !leavingDocument {
            beginEditTransition()
        }
        return synchronized
    }

    /// Keep an independent hold while the file coordinator waits. A navigation
    /// that finishes or rolls back during the wait must not unlock this editor.
    func beginFileMutation(_ owner: UUID) async -> Bool {
        guard mutationOwner == nil, let document, !isInvalidated else { return false }
        mutationOwner = owner
        if !leavingDocument {
            if let sourceSyncTask { await sourceSyncTask.value }
            guard self.document === document, mutationOwner == owner, !isInvalidated else { return false }
            cancelFormattingCommands()
            let synchronized = await surface.synchronizeActiveSource(freezing: true)
            guard synchronized, self.document === document, mutationOwner == owner, !isInvalidated else { return false }
            applyActiveDocumentUpdate()
        }
        return true
    }

    func endFileMutation(_ owner: UUID) {
        guard mutationOwner == owner else { return }
        mutationOwner = nil
        applyActiveDocumentUpdate()
    }

    func prepareForFileMutation() async -> Bool {
        guard let document, !isInvalidated else { return false }
        if !editTransitionIsActive {
            guard await synchronizeActiveEdits() else { return false }
        }
        return await document.flush()
    }

    func acceptRenamedURL(_ renamedURL: URL) {
        guard let document, !isInvalidated else { return }
        let previousURL = document.url
        document.acceptRenamedURL(renamedURL)
        surface.acceptRenamedURL(from: previousURL, to: renamedURL)
        applyActiveDocumentUpdate()
    }
}

/// Transfers an exact installed bridge candidate from an asynchronous surface
/// task to its controller. Until validation succeeds, the surface still owns
/// the candidate and must restore the prior exact frame on every exit.
@MainActor
enum TextCandidateOwnershipHandoff {
    static func reject<Candidate>(
        _ candidate: Candidate,
        because rejection: Error,
        rollback: @MainActor (Candidate) async throws -> Void
    ) async throws -> Never {
        do {
            try await rollback(candidate)
        } catch {
            throw TextDocumentBridgeError.failed(code: "rollback_failed")
        }
        throw rejection
    }
}

private extension TextPresentationController {
    func reportTerminalFailure(_ error: Error) {
        guard terminalSessionFailure == nil, !isInvalidated else { return }
        terminalSessionFailure = error
        cancelFormattingCommands()
        sourceSyncTask?.cancel()
        sourceSyncTask = nil
        preparedReplacement = nil
        surface.retireCover()
        sessionFailureHandler?(error)
    }
}
