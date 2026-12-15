extension TextDocumentPresentationSurface {
    func synchronizeActiveSource(
        freezing: Bool
    ) async -> Bool {
        guard !isInvalidated else { return false }
        let deadline = readinessPolicy.preparationDeadline(using: readinessClock)
        return await coordinator.synchronizeActiveSource(
            in: webView,
            freezing: freezing,
            deadline: deadline
        )
    }
}
