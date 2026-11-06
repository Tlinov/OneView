extension TextDocumentPresentationSurface {
    func synchronizeActiveSource(
        modelSource: String,
        modelSourceRevision: Int,
        freezing: Bool
    ) async -> Bool {
        guard !isInvalidated else { return false }
        let deadline = readinessPolicy.preparationDeadline(using: readinessClock)
        return await coordinator.synchronizeActiveSource(
            in: webView,
            modelSource: modelSource,
            modelSourceRevision: modelSourceRevision,
            freezing: freezing,
            deadline: deadline
        )
    }
}
