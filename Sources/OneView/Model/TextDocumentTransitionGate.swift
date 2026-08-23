import AppKit
import Foundation

@MainActor
package final class TextDocumentTransitionGate {
    private var task: Task<Void, Never>?

    package init() {}

    package func perform(
        afterSynchronizing synchronize: @escaping @MainActor () async -> Bool = { true },
        saving document: EditableTextDocument?,
        transition: @escaping @MainActor () -> Void
    ) {
        task?.cancel()
        task = nil
        guard let document else {
            transition()
            return
        }

        task = Task { [weak self, weak document] in
            guard let document else { return }
            guard await synchronize(), !Task.isCancelled else { return }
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

    package func prepareForTermination(
        _ document: EditableTextDocument?,
        afterSynchronizing synchronize: @MainActor () async -> Bool = { true }
    ) async -> Bool {
        task?.cancel()
        task = nil
        guard let document else { return true }
        guard await synchronize(), !Task.isCancelled else { return false }
        return await document.flush()
    }
}
