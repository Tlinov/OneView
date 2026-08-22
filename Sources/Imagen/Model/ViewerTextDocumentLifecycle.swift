extension ViewerModel {
    var requiresTerminationPreparation: Bool {
        guard let document = currentTextDocument else { return false }
        return document.saveState != .saved
    }

    func prepareForTermination() async -> Bool {
        await textDocumentTransitions.prepareForTermination(currentTextDocument)
    }

    var currentTextDocument: EditableTextDocument? {
        guard case let .presented(_, .text(document)) = state else { return nil }
        return document
    }

    func transitionAfterSavingCurrentDocument(
        _ transition: @escaping @MainActor () -> Void
    ) {
        let document = currentTextDocument
        textDocumentTransitions.perform(afterSaving: document) {
            document?.freezeForTransition()
            transition()
        }
    }
}
