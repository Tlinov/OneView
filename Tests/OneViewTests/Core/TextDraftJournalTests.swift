import Foundation
@testable import OneView
import Testing

struct TextDraftJournalTests {
    @MainActor
    @Test func firstFailureRetainsTheBaseAndAllQueuedDeltasAfterEditorRelease() async throws {
        let recorder = DraftWriteRecorder(failures: [1])
        defer { recorder.cleanup() }
        var editor: DraftEditor? = DraftEditor(recorder, initial: "🌗\r\n")
        weak let document = editor?.document
        try editor?.insert("a")
        try editor?.insert("b")
        try editor?.insert("e\u{301}")
        editor = nil
        #expect(document == nil)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while true {
            if let recovered = try await recorder.store.interruptedDrafts().first {
                #expect(recovered.revision == 3)
                #expect(recovered.source.utf8.elementsEqual("e\u{301}ba🌗\r\n".utf8))
                break
            }
            try #require(ContinuousClock.now < deadline)
            await Task.yield()
        }
        #expect(recorder.attempts == [1, 1, 2, 3])
        #expect(recorder.checkpoints == [1, 1])
    }

    @MainActor
    @Test func aBlockedBurstRetriesOnceThenRecoversExactText() async throws {
        let recorder = DraftWriteRecorder(failures: [1, 2])
        defer { recorder.cleanup() }
        let length = 1024 * 1024
        let editor = DraftEditor(recorder, initial: String(repeating: "a", count: length))
        try editor.insert("🌗", at: length)
        #expect(await !editor.journal.wait())
        #expect(editor.document.recoveryError != nil)
        for offset in 0 ..< 256 {
            try editor.insert("б", at: length + 2 + offset)
        }
        #expect(await !editor.journal.wait())
        #expect(recorder.attempts == [1, 257])
        #expect(editor.journal.protectedRevision == nil)
        #expect(try await recorder.store.pendingDrafts().isEmpty)
        try editor.insert("!\r\n", at: length + 2 + 256)
        #expect(await editor.journal.wait())
        #expect(recorder.attempts == [1, 257, 257, 258])
        #expect(editor.document.recoveryError == nil)
        #expect(editor.journal.protectedRevision == 258)
        let saved = try #require(try await recorder.store.pendingDrafts().first)
        #expect(saved.revision == 258)
        #expect(saved.source.utf8.elementsEqual(editor.document.source.utf8))
    }

    @MainActor
    @Test func waitersSeeTheirOwnWriteAndAFailedDeltaCanResumeFromAnExactCheckpoint() async throws {
        let recorder = DraftWriteRecorder(failures: [2])
        defer { recorder.cleanup() }
        let editor = DraftEditor(recorder, initial: "start")
        recorder.onFirstWrite = { [weak editor] in try editor?.insert("b") }
        try editor.insert("a")
        #expect(await editor.journal.wait())
        #expect(await !editor.journal.wait())
        #expect(editor.journal.protectedRevision == 1)
        #expect(try await recorder.store.pendingDrafts().first?.source == "astart")
        try editor.insert("🌗")
        try editor.insert("c")
        #expect(await editor.journal.wait())
        #expect(recorder.attempts == [1, 2, 4])
        #expect(recorder.checkpoints == [1, 4])
        #expect(try await recorder.store.pendingDrafts().first?.source == "c🌗bastart")
    }

    @MainActor
    @Test func queuedResolveSeparatesFailedEditsFromTheNextBaseline() async throws {
        let recorder = DraftWriteRecorder(failures: [2])
        defer { recorder.cleanup() }
        let editor = DraftEditor(recorder, initial: "start")
        try editor.insert("a")
        try editor.insert("b")
        editor.journal.resolve(editor.document)
        try editor.insert("c")
        #expect(await editor.journal.wait())
        #expect(recorder.attempts == [1, 2, 3])
        #expect(recorder.checkpoints == [1, 3])
        #expect(editor.journal.protectedRevision == 3)
        #expect(try await recorder.store.pendingDrafts().first?.source == "cbastart")
        editor.journal.resolve(editor.document)
        #expect(await editor.journal.wait())
        #expect(try await recorder.store.pendingDrafts().isEmpty)
    }
}

@MainActor
private final class DraftEditor {
    let document: EditableTextDocument
    let journal: TextDraftJournal

    init(_ recorder: DraftWriteRecorder, initial: String) {
        document = EditableTextDocument(
            url: recorder.directory.appendingPathComponent("note.txt"), format: .source(.plain), source: initial
        )
        journal = TextDraftJournal(store: recorder.store, source: initial, append: recorder.append)
    }

    func insert(_ text: String, at offset: Int = 0) throws {
        let edits = try #require(TextDocumentEdit.decode([["from": offset, "to": offset, "insert": text]]))
        try #require(document.apply(edits, composing: true))
        journal.record(edits, revision: document.sourceRevision, document: document)
    }
}

@MainActor
private final class DraftWriteRecorder {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let failures: Set<Int>
    lazy var store = OneViewDraftStore(directory: directory, profileID: "test")
    var attempts: [Int] = []
    var checkpoints: [Int] = []
    var onFirstWrite: (() throws -> Void)?

    init(failures: Set<Int>) {
        self.failures = failures
    }

    func append(_ transaction: OneViewDraftStore.Transaction, id: UUID, revision: Int) async throws {
        attempts.append(revision)
        if transaction.baseline != nil { checkpoints.append(revision) }
        if attempts.count == 1 { try onFirstWrite?() }
        if failures.contains(attempts.count) { throw CocoaError(.fileWriteOutOfSpace) }
        try await store.append(transaction, id: id, revision: revision)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directory)
    }
}
