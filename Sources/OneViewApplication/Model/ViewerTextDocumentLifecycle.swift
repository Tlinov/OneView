import AppKit
import OneView

extension ViewerModel {
    var requiresTerminationPreparation: Bool {
        currentTextPresentation != nil
    }

    func saveTextDocument() {
        guard !textDocumentTransitions.isPreparingForTermination,
              let presentation = currentTextPresentation,
              let document = presentation.document,
              let window = presentation.inputState.window,
              window.attachedSheet == nil
        else { return }
        Task { [weak self, weak window] in
            let synchronized = await presentation.synchronizeActiveEdits()
            guard let self, let window, !textDocumentTransitions.isPreparingForTermination,
                  currentTextDocument === document
            else { return }
            if synchronized {
                _ = await document.flush()
                guard case .failed = document.saveState else { return }
            }
            guard !textDocumentTransitions.isPreparingForTermination, currentTextDocument === document else { return }
            _ = await TextDocumentSaveRecovery.resolve(
                document, in: window, synchronized: synchronized, closing: false
            )
        }
    }

    func prepareForTermination(in window: NSWindow? = nil) async -> Bool {
        await textDocumentTransitions.prepareForTermination {
            if pendingAsset != nil { cancelOpening() }
            guard let presentation = currentTextPresentation, let document = presentation.document else { return true }
            let synchronized = await presentation.synchronizeActiveEdits(freezing: true)
            guard currentTextDocument === document else { return false }
            if synchronized {
                if await document.hasSavedCopyOfCurrentEdits() { return currentTextDocument === document }
                if await document.flush() { return currentTextDocument === document }
            }
            guard currentTextDocument === document else { return false }
            if let window {
                let canClose = await TextDocumentSaveRecovery.resolve(
                    document, in: window, synchronized: synchronized, closing: true
                )
                if canClose { return currentTextDocument === document }
            }
            presentation.endEditTransition(allowsEditing: true)
            return false
        }
    }

    func cancelTerminationPreparation() {
        currentTextPresentation?.endEditTransition(allowsEditing: true)
        textDocumentTransitions.finishTerminationPreparation()
    }

    func finishClosingTextDocument() {
        defer { textDocumentTransitions.finishTerminationPreparation() }
        guard currentTextPresentation != nil else { return }
        cancelOpening()
        clearCommittedPresentation()
    }

    var currentTextPresentation: TextPresentationController? {
        guard case let .presented(_, .text(presentation)) = state else { return nil }
        return presentation
    }

    var currentTextDocument: EditableTextDocument? {
        currentTextPresentation?.document
    }

    var canToggleTextViewMode: Bool {
        guard case let .presented(asset, .text(text)) = visibleFileState,
              text === currentTextPresentation, text.offersTextViews else { return false }
        guard let pendingAsset else { return true }
        return pendingAsset.presentationSessionID == asset.presentationSessionID
    }

    func toggleTextViewMode() {
        guard canToggleTextViewMode, let text = currentTextPresentation else { return }
        let mode: TextDocumentViewMode = preferences.textViewMode == .source ? .automatic : .source
        preferences.textViewMode = mode
        Task { await text.setViewMode(mode) }
    }

    func transitionAfterSavingCurrentDocument(
        _ transition: @escaping @MainActor () -> Void
    ) {
        let document = currentTextDocument
        let presentation = currentTextPresentation
        textDocumentTransitions.perform(
            afterSynchronizing: {
                await presentation?.synchronizeActiveEdits(freezing: true) ?? true
            },
            saving: document,
            recover: { [weak self] synchronized in
                guard let presentation, let document, self?.currentTextDocument === document else { return false }
                if let window = presentation.inputState.window {
                    let recovered = await TextDocumentSaveRecovery.resolve(
                        document, in: window, synchronized: synchronized, closing: false
                    )
                    if recovered, self?.currentTextDocument === document { return true }
                }
                if !Task.isCancelled { presentation.endEditTransition(allowsEditing: true) }
                return false
            },
            transition: transition
        )
    }
}
