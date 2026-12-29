import Foundation

/// A single writer drains each document in order. It owns accepted edits
/// independently of the editor, including across a temporary storage failure.
@MainActor
final class TextDraftJournal {
    typealias Append = @MainActor (OneViewDraftStore.Transaction, UUID, Int) async throws -> Void

    private struct Write {
        let transaction: OneViewDraftStore.Transaction
        let revision: Int
    }

    private enum Operation {
        case append(Write)
        case remove(Int)
        case wait(CheckedContinuation<Bool, Never>)
    }

    private let store: OneViewDraftStore
    private let append: Append
    private let id = UUID()
    private var baseline: String?
    private weak var document: EditableTextDocument?
    private var queue: ArraySlice<Operation> = []
    private var uncommitted: ArraySlice<Write> = []
    private var writing = false
    private var started = false
    private var succeeded = true
    private(set) var protectedRevision: Int?

    init(store: OneViewDraftStore, source: String, append: Append? = nil) {
        self.store = store
        baseline = source
        self.append = append ?? { transaction, id, revision in
            try await store.append(transaction, id: id, revision: revision)
        }
    }

    deinit {
        guard started else { return }
        Task { [store, id] in await store.detach(id) }
    }

    func record(
        _ edits: [TextDocumentEdit]?,
        revision: Int,
        document: EditableTextDocument
    ) {
        self.document = document
        let change = OneViewDraftStore.Transaction(
            url: document.url,
            baseline: edits == nil ? document.source : baseline,
            edits: edits ?? [],
            fingerprint: document.sourceFingerprint,
            encoding: document.encoding.map(DraftEncoding.init)
        )
        baseline = nil
        enqueue(.append(Write(transaction: change, revision: revision)))
    }

    func resolve(_ document: EditableTextDocument) {
        guard baseline == nil else { return }
        baseline = document.source
        enqueue(.remove(document.sourceRevision))
    }

    func wait() async -> Bool {
        guard writing else { return succeeded }
        // A waiter observes its own revision even if typing continues.
        return await withCheckedContinuation { queue.append(.wait($0)) }
    }

    private func enqueue(_ operation: Operation) {
        queue.append(operation)
        guard !writing else { return }
        started = true
        writing = true
        Task { await drain() }
    }

    private func drain() async {
        while let operation = queue.popFirst() {
            if queue.isEmpty { queue = [] }
            do {
                switch operation {
                case let .wait(waiter):
                    waiter.resume(returning: succeeded)
                    continue
                case let .remove(revision):
                    // A verified save or explicit discard ends this chain.
                    uncommitted = []
                    try await store.remove(id: id, through: revision)
                    protectedRevision = nil
                case let .append(write):
                    let retrying = !uncommitted.isEmpty
                    if write.transaction.baseline != nil { uncommitted = [] }
                    uncommitted.append(write)
                    if retrying {
                        // One retry per waiting burst. Never wait through a
                        // second SQLite busy timeout for every queued key.
                        if case .append = queue.first { continue }
                        prepareRetry(through: write)
                    }
                    try await commit()
                }
                succeeded = true
                document?.reportDraftError(nil)
            } catch {
                succeeded = false
                document?.reportDraftError(error.localizedDescription)
            }
        }
        writing = false
    }

    private func prepareRetry(through latest: Write) {
        // If the previous database base is unavailable, resume from an exact
        // checkpoint. Otherwise retain just one base plus compact deltas.
        // Bound replay after prolonged failures and never read newer edits
        // into an earlier revision or across a save/discard boundary.
        guard uncommitted.first?.transaction.baseline == nil || uncommitted.count > 128,
              let document, document.sourceRevision == latest.revision else { return }
        let change = OneViewDraftStore.Transaction(
            url: latest.transaction.url, baseline: document.source, edits: [],
            fingerprint: latest.transaction.fingerprint, encoding: latest.transaction.encoding
        )
        uncommitted = [Write(transaction: change, revision: latest.revision)]
    }

    private func commit() async throws {
        while let write = uncommitted.first {
            // Every accepted revision still gets its own SQLite transaction.
            try await append(write.transaction, id, write.revision)
            protectedRevision = write.revision
            uncommitted.removeFirst()
        }
        uncommitted = []
    }
}
