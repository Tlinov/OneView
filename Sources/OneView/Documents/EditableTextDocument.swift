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

    var sourceFingerprint: String? {
        fileSnapshot?.fingerprint
    }

    package func acceptRenamedURL(_ renamedURL: URL) {
        url = renamedURL
        fileSnapshot?.move(to: renamedURL)
    }

    @Published package private(set) var source: String
    @Published package private(set) var saveState: SaveState = .saved
    private let writer: PersistenceWriter
    private var fileSnapshot: TextDocumentLoader.FileSnapshot?
    private(set) var sourceRevision = 0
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
        writer: AsyncWriter? = nil
    ) {
        self.url = url
        self.format = format
        self.source = source
        self.fileSnapshot = fileSnapshot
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
    func replaceSource(_ source: String) -> Bool {
        replaceSource(source, composing: false)
    }

    func replaceSource(_ source: String, composing: Bool) -> Bool {
        guard !self.source.utf8.elementsEqual(source.utf8) else { return true }
        self.source = source
        sourceRevision += 1
        saveState = autosaveFailure.map(SaveState.failed) ?? .modified
        autosaveTask?.cancel()
        if !composing { scheduleAutosave() }
        return true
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
        return true
    }

    package func flush() async -> Bool {
        let expectedRevision = sourceRevision

        while true {
            let task: Task<SaveResult, Never>
            switch saveState {
            case .saved:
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
        guard result.sequence == saveSequence else { return }
        saveTask = nil
        writeTail = nil
        fileSnapshot = result.fileSnapshot
        autosaveFailure = result.errorDescription
        if let errorDescription = result.errorDescription {
            saveState = .failed(errorDescription)
        } else {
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
