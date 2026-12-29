import Foundation

@MainActor
package final class EditableTextDocument: ObservableObject {
    typealias AsyncWriter = @Sendable (_ snapshot: String, _ url: URL) async throws -> Void
    private typealias PersistenceWriter = @Sendable (
        _ source: String,
        _ url: URL,
        _ fileSnapshot: TextDocumentLoader.FileSnapshot?
    ) async throws -> TextDocumentLoader.FileSnapshot?

    package enum SaveState: Equatable {
        case saved
        case modified
        case saving
        case failed(String)
    }

    private struct SaveResult {
        let sequence: Int
        let sourceRevision: Int
        let fileSnapshot: TextDocumentLoader.FileSnapshot?
        let errorDescription: String?

        var succeeded: Bool {
            errorDescription == nil
        }
    }

    package private(set) var url: URL
    package let format: TextDocumentFormat

    var encoding: TextDocumentLoader.TextEncoding? {
        fileSnapshot?.encoding
    }

    package var sourceFingerprint: String? {
        fileSnapshot?.fingerprint
    }

    package func acceptRenamedURL(_ renamedURL: URL) {
        url = renamedURL
        fileSnapshot?.move(to: renamedURL)
    }

    /// Read-only previews keep the loaded string. Editable documents own their
    /// UTF-16 storage. The next edit invalidates only the cached Swift snapshot.
    private enum Storage {
        case loaded(String)
        case editable(NSMutableString, snapshot: String?)
    }

    private var storage: Storage
    private var cachedWordCount: Int?

    package var wordCount: Int {
        if let cachedWordCount { return cachedWordCount }
        let count = TextDocumentEdit.countWords(in: source)
        cachedWordCount = count
        return count
    }

    package var source: String {
        switch storage {
        case let .loaded(value), let .editable(_, .some(value)):
            return value
        case let .editable(buffer, nil):
            let value = buffer as String
            storage = .editable(buffer, snapshot: value)
            return value
        }
    }

    @Published package private(set) var saveState: SaveState = .saved
    @Published package private(set) var recoveryError: String?
    private let journal: TextDraftJournal?
    var protectedRevision: Int? {
        journal?.protectedRevision
    }

    func reportDraftError(_ message: String?) {
        if recoveryError != message { recoveryError = message }
    }

    @discardableResult
    package func awaitRecoveryWrites() async -> Bool {
        await journal?.wait() ?? true
    }

    @discardableResult
    package func discardDraft() async -> Bool {
        autosaveTask?.cancel()
        journal?.resolve(self)
        return await awaitRecoveryWrites()
    }

    private let writer: PersistenceWriter
    private var fileSnapshot: TextDocumentLoader.FileSnapshot?
    @Published private(set) var sourceRevision = 0
    private var savedCopy: (revision: Int, file: TextDocumentLoader.FileSnapshot)?
    private var autosaveTask: Task<Void, Never>?
    private var autosaveFailure: String?
    private var saveSequence = 0
    private var saveTask: Task<SaveResult, Never>?
    private var writeTail: Task<SaveResult, Never>?

    init(
        url: URL,
        format: TextDocumentFormat,
        source: String,
        fileSnapshot: TextDocumentLoader.FileSnapshot? = nil,
        draftStore: OneViewDraftStore? = nil,
        writer: AsyncWriter? = nil
    ) {
        self.url = url
        self.format = format
        storage = .loaded(source)
        self.fileSnapshot = fileSnapshot
        journal = draftStore.map { TextDraftJournal(store: $0, source: source) }
        self.writer = if let writer {
            { source, url, snapshot in
                try await writer(source, url)
                return snapshot
            }
        } else {
            Self.atomicWriter
        }
    }

    package var isModified: Bool {
        if case .modified = saveState {
            return true
        }
        if case .failed = saveState {
            return true
        }
        return false
    }

    @discardableResult
    func replaceSource(_ source: String, composing: Bool = false) -> Bool {
        guard !self.source.utf8.elementsEqual(source.utf8) else { return false }
        storage = .loaded(source)
        cachedWordCount = nil
        didEdit(composing: composing)
        return true
    }

    func prepareForEditing() async {
        guard case let .loaded(value) = storage else { return }
        let revision = sourceRevision
        let buffer = await Self.editingBuffer(value)
        guard !Task.isCancelled, revision == sourceRevision, case .loaded = storage else { return }
        storage = .editable(buffer, snapshot: value)
    }

    @concurrent
    private nonisolated static func editingBuffer(_ text: String) async -> sending NSMutableString {
        NSMutableString(string: text)
    }

    func apply(_ edits: [TextDocumentEdit], composing: Bool) -> Bool {
        let buffer = switch storage {
        case let .loaded(value): NSMutableString(string: value)
        case let .editable(value, _): value
        }
        switch TextDocumentEdit.apply(edits, to: buffer, wordCount: &cachedWordCount) {
        case .invalid: return false
        case .unchanged: return true
        case .changed:
            storage = .editable(buffer, snapshot: nil)
            didEdit(composing: composing, edits: edits)
            return true
        }
    }

    private func didEdit(composing: Bool, edits: [TextDocumentEdit]? = nil) {
        sourceRevision += 1
        journal?.record(edits, revision: sourceRevision, document: self)
        let state = autosaveFailure.map(SaveState.failed) ?? .modified
        if saveState != state { saveState = state }
        if composing {
            autosaveTask?.cancel()
        } else {
            scheduleAutosave()
        }
    }

    func scheduleAutosave() {
        autosaveTask?.cancel()
        guard fileSnapshot != nil, autosaveFailure == nil, case .modified = saveState else { return }
        let revision = sourceRevision
        autosaveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
            guard let self, revision == sourceRevision, case .modified = saveState else { return }
            enqueueSave()
        }
    }

    package func save() {
        guard isModified else { return }
        enqueueSave()
    }

    package func hasSavedCopyOfCurrentEdits() async -> Bool {
        guard let savedCopy, savedCopy.revision == sourceRevision else { return false }
        let stillMatches = await Task.detached(priority: .userInitiated) {
            (try? savedCopy.file.verifyContents(at: savedCopy.file.targetURL)) != nil
        }.value
        return stillMatches && savedCopy.revision == sourceRevision
    }

    package func saveCopy(to url: URL) async throws -> Bool {
        let target = url.standardizedFileURL.resolvingSymlinksInPath()
        guard target != self.url.standardizedFileURL.resolvingSymlinksInPath() else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: url])
        }
        let source = source
        let revision = sourceRevision
        let encoding = encoding
        let copy = try await Task.detached(priority: .userInitiated) {
            try TextDocumentLoader.saveCopy(source, encoding: encoding, to: target)
        }.value
        guard sourceRevision == revision else { return false }
        savedCopy = (revision, copy)
        journal?.resolve(self)
        await awaitRecoveryWrites()
        return sourceRevision == revision
    }

    /// Honor writes already scheduled before the surface failed. A composing
    /// or conflicted revision has no scheduled autosave and needs recovery.
    package func awaitActiveSave() async -> Bool {
        await autosaveTask?.value
        if let saveTask { await finishSave(saveTask.value) }
        return saveState == .saved
    }

    package func flush() async -> Bool {
        let expectedRevision = sourceRevision

        while true {
            let task: Task<SaveResult, Never>
            switch saveState {
            case .saved:
                await awaitRecoveryWrites()
                return sourceRevision == expectedRevision
            case .modified, .failed:
                task = enqueueSave()
            case .saving:
                guard let currentTask = saveTask else { return false }
                task = currentTask
            }

            let result = await task.value
            finishSave(result)

            guard sourceRevision == expectedRevision, result.succeeded else { return false }
        }
    }

    @discardableResult
    private func enqueueSave() -> Task<SaveResult, Never> {
        autosaveTask?.cancel()
        autosaveTask = nil
        let snapshot = source
        let snapshotRevision = sourceRevision
        let url = url
        let writer = writer
        let fileSnapshot = fileSnapshot
        let previous = writeTail
        saveSequence += 1
        let sequence = saveSequence
        saveState = .saving
        let task = Task.detached(priority: .userInitiated) {
            let previousResult = await previous?.value
            let expectedFileSnapshot = if let previousResult {
                previousResult.fileSnapshot
            } else {
                fileSnapshot
            }
            do {
                let savedSnapshot = try await writer(snapshot, url, expectedFileSnapshot)
                return SaveResult(
                    sequence: sequence,
                    sourceRevision: snapshotRevision,
                    fileSnapshot: savedSnapshot,
                    errorDescription: nil
                )
            } catch {
                return SaveResult(
                    sequence: sequence,
                    sourceRevision: snapshotRevision,
                    fileSnapshot: expectedFileSnapshot,
                    errorDescription: error.localizedDescription
                )
            }
        }
        writeTail = task
        saveTask = task
        Task { [weak self, task] in
            let result = await task.value
            self?.finishSave(result)
        }
        return task
    }

    private func finishSave(_ result: SaveResult) {
        guard result.sequence == saveSequence, saveTask != nil else { return }
        saveTask = nil
        writeTail = nil
        fileSnapshot = result.fileSnapshot
        autosaveFailure = result.errorDescription
        if let errorDescription = result.errorDescription {
            saveState = .failed(errorDescription)
        } else {
            if sourceRevision == result.sourceRevision { journal?.resolve(self) }
            saveState = sourceRevision == result.sourceRevision ? .saved : .modified
        }
    }

    private nonisolated static func atomicWriter(
        _ source: String,
        _ url: URL,
        _ fileSnapshot: TextDocumentLoader.FileSnapshot?
    ) async throws -> TextDocumentLoader.FileSnapshot? {
        guard let fileSnapshot else {
            throw TextDocumentPersistenceError.missingFileSnapshot
        }
        return try await TextDocumentLoader.save(
            source,
            to: url,
            replacing: fileSnapshot
        )
    }
}
