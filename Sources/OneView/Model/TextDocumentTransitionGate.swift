import AppKit
import Foundation

@MainActor
package final class TextDocumentTransitionGate {
    private(set) var task: Task<Void, Never>?
    package private(set) var isPreparingForTermination = false

    package init() {}

    package func perform(
        afterSynchronizing synchronize: @escaping @MainActor () async -> Bool = { true },
        saving document: EditableTextDocument?,
        recover: @escaping @MainActor (_ synchronized: Bool) async -> Bool = { _ in NSSound.beep(); return false },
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
            let synchronized = await synchronize()
            guard !Task.isCancelled else { return }
            let saved = synchronized ? await document.flush() : false
            guard let self, !Task.isCancelled else { return }
            if !saved {
                let recovered = await recover(synchronized)
                guard !Task.isCancelled, recovered else { return }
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
