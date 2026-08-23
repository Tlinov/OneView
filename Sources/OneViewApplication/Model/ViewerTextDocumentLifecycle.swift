import OneView

extension ViewerModel {
    var requiresTerminationPreparation: Bool {
        currentTextPresentation != nil
    }

    func prepareForTermination() async -> Bool {
        let presentation = currentTextPresentation
        return await textDocumentTransitions.prepareForTermination(
            presentation?.document,
            afterSynchronizing: {
                await presentation?.synchronizeActiveEdits() ?? true
            }
        )
    }

    var currentTextPresentation: TextPresentationController? {
        guard case let .presented(_, .text(presentation)) = state else { return nil }
        return presentation
    }

    var currentTextDocument: EditableTextDocument? {
        currentTextPresentation?.document
    }

    func transitionAfterSavingCurrentDocument(
        _ transition: @escaping @MainActor () -> Void
    ) {
        let document = currentTextDocument
        let presentation = currentTextPresentation
        textDocumentTransitions.perform(
            afterSynchronizing: {
                await presentation?.synchronizeActiveEdits() ?? true
            },
            saving: document,
            transition: {
                presentation?.beginEditTransition()
                transition()
            }
        )
    }
}
