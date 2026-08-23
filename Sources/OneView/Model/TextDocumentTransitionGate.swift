import AppKit
import Foundation

@MainActor
package final class TextDocumentTransitionGate {
    private var task: Task<Void, Never>?

    package init() {}

    package func perform(
        afterSaving document: EditableTextDocument?,
        transition: @escaping @MainActor () -> Void
    ) {
        task?.cancel()
        task = nil
        guard let document, document.saveState != .saved else {
            transition()
            return
        }

        task = Task { [weak self, weak document] in
            guard let document else { return }
            let saved = await document.flush()
            guard let self, !Task.isCancelled else { return }
            guard saved else {
                // Переход отклонён из-за несохранённых правок — стандартный
                // системный отказ вместо молчаливого «ничего не произошло».
                NSSound.beep()
                return
            }
            task = nil
            transition()
        }
    }

    package func prepareForTermination(_ document: EditableTextDocument?) async -> Bool {
        task?.cancel()
        task = nil
        guard let document else { return true }
        return await document.flush()
    }
}
