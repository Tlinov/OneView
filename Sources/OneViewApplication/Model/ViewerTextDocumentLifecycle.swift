import AppKit
import OneView

extension ViewerModel {
    func retainInterruptedDocument(_ document: EditableTextDocument, window: NSWindow?) {
        strandedDocument = document
        recoveryWindow = window
        Task { [weak self] in
            guard await document.awaitActiveSave(), let self, strandedDocument === document else { return }
            strandedDocument = nil
            recoveryWindow = nil
        }
    }

    var requiresTerminationPreparation: Bool {
        currentTextDocument != nil
    }

    var currentTextPresentation: TextPresentationController? {
        guard case let .presented(_, .text(presentation)) = state else { return nil }
        return presentation
    }

    /// The last accepted document outlives a failed web content process.
    var currentTextDocument: EditableTextDocument? {
        strandedDocument ?? currentTextPresentation?.document
    }

    func saveTextDocument() {
        guard !textDocumentTransitions.isPreparingForTermination,
              let document = currentTextDocument,
              let window = recoveryWindow ?? currentTextPresentation?.inputState.window,
              window.attachedSheet == nil
        else { return }
        let presentation = currentTextPresentation
        Task { [weak self, weak window] in
            if presentation == nil, await document.awaitActiveSave() { return }
            let synchronized = await presentation?.synchronizeActiveEdits() ?? false
            guard let self, let window, !textDocumentTransitions.isPreparingForTermination,
                  currentTextDocument === document else { return }
            if synchronized {
                _ = await document.flush()
                guard case .failed = document.saveState else { return }
            }
            guard !textDocumentTransitions.isPreparingForTermination, currentTextDocument === document else { return }
            _ = await TextDocumentSaveRecovery.resolve(
                document, in: window, synchronized: synchronized, closing: false,
                detached: strandedDocument === document
            )
        }
    }

    /// The save can finish and release a detached document before its exit
    /// resumes. Only the same failed presentation may finish that request.
    private func canFinishExit(of document: EditableTextDocument?, epoch: UInt64) -> Bool {
        if currentTextDocument === document { return true }
        guard operationEpoch == epoch, case .failed = state, currentTextDocument == nil else { return false }
        return document?.saveState == .saved
    }

    func prepareForTermination(in window: NSWindow? = nil) async -> Bool {
        await textDocumentTransitions.prepareForTermination {
            if pendingAsset != nil { cancelOpening() }
            guard let document = currentTextDocument else { return true }
            let exitEpoch = operationEpoch
            let presentation = currentTextPresentation
            if presentation == nil, await document.awaitActiveSave() {
                return canFinishExit(of: document, epoch: exitEpoch)
            }
            let synchronized = await presentation?.synchronizeActiveEdits(freezing: true) ?? false
            guard currentTextDocument === document else { return false }
            if synchronized || strandedDocument === document,
               await document.hasSavedCopyOfCurrentEdits() { return canFinishExit(of: document, epoch: exitEpoch) }
            if synchronized, await document.flush() { return canFinishExit(of: document, epoch: exitEpoch) }
            guard currentTextDocument === document else { return false }
            if let window {
                let canClose = await TextDocumentSaveRecovery.resolve(
                    document, in: window, synchronized: synchronized, closing: true,
                    detached: strandedDocument === document
                )
                if canClose { return canFinishExit(of: document, epoch: exitEpoch) }
            }
            presentation?.endEditTransition(allowsEditing: true)
            return false
        }
    }

    func cancelTerminationPreparation() {
        currentTextPresentation?.endEditTransition(allowsEditing: true)
        textDocumentTransitions.finishTerminationPreparation()
    }

    func finishClosingTextDocument() {
        defer { textDocumentTransitions.finishTerminationPreparation() }
        guard currentTextDocument != nil else { return }
        cancelOpening()
        strandedDocument = nil
        recoveryWindow = nil
        clearCommittedPresentation()
    }

    var canToggleTextViewMode: Bool {
        canToggleTextViewMode(whileOpening: pendingAsset)
    }

    func canToggleTextViewMode(whileOpening pendingAsset: ImageAsset?) -> Bool {
        guard case let .presented(asset, .text(text)) = visibleFileState,
              text === currentTextPresentation, text.offersTextViews else { return false }
        guard let pendingAsset else { return true }
        return pendingAsset.presentationSessionID == asset.presentationSessionID
    }

    func toggleTextViewMode() {
        guard canToggleTextViewMode, let text = currentTextPresentation, let document = text.document else { return }
        let mode: TextDocumentViewMode = (pendingTextMode?.mode ?? text.viewMode) == .source ? .automatic : .source
        let request = UUID()
        pendingTextMode = (request, mode)
        Task { [weak self] in
            guard self?.pendingTextMode?.id == request, self?.currentTextPresentation === text,
                  text.document === document else { return }
            let accepted = await text.setViewMode(mode)
            guard let self, pendingTextMode?.id == request else { return }
            pendingTextMode = nil
            guard accepted, currentTextPresentation === text, text.document === document else { return }
            preferences.textViewMode = mode
        }
    }

    func transitionAfterSavingCurrentDocument(
        _ transition: @escaping @MainActor () -> Void
    ) {
        let exitEpoch = operationEpoch
        let document = currentTextDocument
        let presentation = currentTextPresentation
        textDocumentTransitions.perform(
            afterSynchronizing: {
                if presentation == nil { return await document?.awaitActiveSave() ?? false }
                return await presentation?.synchronizeActiveEdits(freezing: true) ?? false
            },
            saving: document,
            recover: { [weak self] synchronized in
                guard let self, let document, currentTextDocument === document else { return false }
                if synchronized || strandedDocument === document,
                   await document.hasSavedCopyOfCurrentEdits() { return currentTextDocument === document }
                if let window = recoveryWindow ?? presentation?.inputState.window {
                    let recovered = await TextDocumentSaveRecovery.resolve(
                        document, in: window, synchronized: synchronized, closing: false,
                        detached: strandedDocument === document
                    )
                    if recovered, currentTextDocument === document { return true }
                }
                if !Task.isCancelled { presentation?.endEditTransition(allowsEditing: true) }
                return false
            },
            transition: { [weak self] in
                guard let self, canFinishExit(of: document, epoch: exitEpoch) else { return }
                if let document, strandedDocument === document {
                    strandedDocument = nil
                    recoveryWindow = nil
                }
                let previousEpoch = operationEpoch
                transition()
                if previousEpoch == operationEpoch, currentTextPresentation === presentation {
                    presentation?.endEditTransition(allowsEditing: true)
                }
            }
        )
    }
}
