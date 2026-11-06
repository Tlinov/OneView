import AppKit
import Foundation

@MainActor
package final class TextDocumentTransitionGate {
    private var task: Task<Void, Never>?
    package private(set) var isPreparingForTermination = false

    package init() {}

    package func perform(
        afterSynchronizing synchronize: @escaping @MainActor () async -> Bool = { true },
        saving document: EditableTextDocument?,
        transition: @escaping @MainActor () -> Void
    ) {
        guard !isPreparingForTermination else { return }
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

    package func prepareForTermination(_ prepare: @MainActor () async -> Bool) async -> Bool {
        guard !isPreparingForTermination else { return false }
        isPreparingForTermination = true
        task?.cancel()
        task = nil
        let prepared = await prepare()
        if !prepared { finishTerminationPreparation() }
        return prepared
    }

    package func finishTerminationPreparation() {
        isPreparingForTermination = false
    }
}
