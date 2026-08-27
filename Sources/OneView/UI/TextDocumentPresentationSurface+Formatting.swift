extension TextDocumentPresentationSurface {
    func applyFormatting(_ command: TextDocumentFormattingCommand) async throws -> Bool {
        guard !isInvalidated else { return false }
        let deadline = readinessClock.deadline(after: .seconds(2))
        return try await coordinator.applyFormatting(
            command,
            in: webView,
            deadline: deadline
        )
    }
}
