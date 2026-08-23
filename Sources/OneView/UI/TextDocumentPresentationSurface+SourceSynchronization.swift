extension TextDocumentPresentationSurface {
    func synchronizeActiveSource(
        modelSource: String,
        modelSourceRevision: Int
    ) async -> Bool {
        guard !isInvalidated else { return false }
        let deadline = readinessPolicy.preparationDeadline(using: readinessClock)
        return await coordinator.synchronizeActiveSource(
            in: webView,
            modelSource: modelSource,
            modelSourceRevision: modelSourceRevision,
            deadline: deadline
        )
    }
}
