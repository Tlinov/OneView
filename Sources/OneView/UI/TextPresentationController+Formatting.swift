import Foundation

package extension TextPresentationController {
    var supportsMarkdownFormatting: Bool {
        acceptsUserEdits
            && (document?.format == .markdown || (viewMode == .automatic && document?.format == .source(.plain)))
    }

    func applyFormatting(_ command: TextDocumentFormattingCommand) {
        guard supportsMarkdownFormatting, let expectedDocument = document else { return }
        let predecessor = formattingTail
        let operationID = UUID()
        let task = Task { @MainActor [weak self, weak expectedDocument] in
            await predecessor?.value
            guard let self else { return }
            defer { finishFormattingCommand(operationID) }
            guard !Task.isCancelled,
                  document === expectedDocument,
                  supportsMarkdownFormatting
            else { return }
            _ = try? await surface.applyFormatting(command)
        }
        formattingTasks[operationID] = task
        formattingTail = task
        formattingTailID = operationID
    }

    internal func cancelFormattingCommands() {
        for task in formattingTasks.values {
            task.cancel()
        }
        formattingTasks.removeAll()
        formattingTail = nil
        formattingTailID = nil
    }

    private func finishFormattingCommand(_ operationID: UUID) {
        formattingTasks[operationID] = nil
        if formattingTailID == operationID {
            formattingTail = nil
            formattingTailID = nil
        }
    }
}
