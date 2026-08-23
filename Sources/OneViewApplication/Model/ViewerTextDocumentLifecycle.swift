import OneView

extension ViewerModel {
    var requiresTerminationPreparation: Bool {
        guard let document = currentTextDocument else { return false }
        return document.saveState != .saved
    }

    func prepareForTermination() async -> Bool {
        await textDocumentTransitions.prepareForTermination(currentTextDocument)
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
        textDocumentTransitions.perform(afterSaving: document) {
            presentation?.beginEditTransition()
            transition()
        }
    }
}
