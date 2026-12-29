import Foundation

/// One chain per document. The task owns its input, so destroying the editor
/// cannot cancel an accepted write. Only the first delta needs the base string.
@MainActor
final class TextDraftJournal {
    private let store: OneViewDraftStore
    private let id = UUID()
    private var baseline: String?
    private var tail: Task<Bool, Never>?
    private(set) var protectedRevision: Int?

    init(store: OneViewDraftStore, source: String) {
        self.store = store
        baseline = source
    }

    deinit {
        guard let tail else { return }
        Task { [store, id] in
            _ = await tail.value
            await store.detach(id)
        }
    }

    func record(
        _ edits: [TextDocumentEdit]?,
        revision: Int,
        document: EditableTextDocument
    ) {
        let checkpoint = edits == nil || document.recoveryError != nil
        let transaction = OneViewDraftStore.Transaction(
            url: document.url,
            baseline: checkpoint ? document.source : baseline,
            edits: checkpoint ? [] : edits ?? [],
            fingerprint: document.sourceFingerprint,
            encoding: document.encoding.map(DraftEncoding.init)
        )
        baseline = nil
        tail = Task { [weak self, weak document, previous = tail, store, id] in
            let ready = await previous?.value ?? true
            do {
                guard ready || transaction.baseline != nil else { throw CocoaError(.fileWriteUnknown) }
                try await store.append(transaction, id: id, revision: revision)
                self?.protectedRevision = revision
                document?.reportDraftError(nil)
                return true
            } catch {
                document?.reportDraftError(error.localizedDescription)
                return false
            }
        }
    }

    func resolve(_ document: EditableTextDocument) {
        guard baseline == nil else { return }
        baseline = document.source
        let revision = document.sourceRevision
        tail = Task { [weak self, weak document, previous = tail, store, id] in
            _ = await previous?.value
            do {
                try await store.remove(id: id, through: revision)
                self?.protectedRevision = nil
                document?.reportDraftError(nil)
                return true
            } catch {
                document?.reportDraftError(error.localizedDescription)
                return false
            }
        }
    }

    func wait() async -> Bool {
        await tail?.value ?? true
    }
}
