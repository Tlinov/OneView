import Foundation

@MainActor
final class EditableTextDocument: ObservableObject {
    typealias AsyncWriter = @Sendable (_ snapshot: String, _ url: URL) async throws -> Void
    private typealias PersistenceWriter = @Sendable (
        _ source: String,
        _ url: URL,
        _ fileSnapshot: TextDocumentLoader.FileSnapshot?
    ) async throws -> TextDocumentLoader.FileSnapshot?

    enum SaveState: Equatable {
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

    private(set) var url: URL
    let format: TextDocumentFormat

    func acceptRenamedURL(_ renamedURL: URL) {
        url = renamedURL
        if let fileSnapshot {
            self.fileSnapshot = TextDocumentLoader.FileSnapshot(
                encoding: fileSnapshot.encoding,
                fingerprint: FileContentFingerprint.make(for: renamedURL)
            )
        }
    }

    @Published private(set) var source: String
    @Published private(set) var saveState: SaveState = .saved
    @Published private(set) var acceptsEdits = true
    private let writer: PersistenceWriter
    private var fileSnapshot: TextDocumentLoader.FileSnapshot?
    private var storedMarkdownPresentation: MarkdownDocumentPresentation?
    private(set) var sourceRevision = 0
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
        storedMarkdownPresentation = format.markdownPresentation(source)
        self.writer = if let writer {
            { source, url, snapshot in
                try await writer(source, url)
                return snapshot
            }
        } else {
            Self.atomicWriter
        }
    }

    var documentSource: String? {
        storedMarkdownPresentation?.source
    }

    var markdownPresentation: MarkdownDocumentPresentation? {
        storedMarkdownPresentation
    }

    var isModified: Bool {
        if case .modified = saveState { return true }
        if case .failed = saveState { return true }
        return false
    }

    @discardableResult
    func replaceSource(_ source: String) -> Bool {
        replaceSource(
            source,
            markdownPresentation: format.markdownPresentation(source)
        )
    }

    @discardableResult
    func replaceDocumentSource(_ documentSource: String) -> Bool {
        guard let currentPresentation = storedMarkdownPresentation,
              let source = currentPresentation.editingProfile.authoredSource(from: documentSource)
        else { return false }
        return replaceSource(
            source,
            markdownPresentation: MarkdownDocumentPresentation(
                source: documentSource,
                editingProfile: currentPresentation.editingProfile
            )
        )
    }

    func save() {
        guard acceptsEdits else { return }
        enqueueSave()
    }

    @discardableResult
    func freezeForTransition() -> Bool {
        guard saveState == .saved else { return false }
        acceptsEdits = false
        return true
    }

    func flush() async -> Bool {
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

            guard sourceRevision == expectedRevision else { return false }
            guard result.succeeded else { return false }
        }
    }

    @discardableResult
    private func enqueueSave() -> Task<SaveResult, Never> {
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
            let expectedFileSnapshot = previousResult?.succeeded == true
                ? previousResult?.fileSnapshot
                : fileSnapshot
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
        if let errorDescription = result.errorDescription {
            saveState = .failed(errorDescription)
        } else {
            fileSnapshot = result.fileSnapshot
            saveState = sourceRevision == result.sourceRevision ? .saved : .modified
        }
    }

    private func replaceSource(
        _ source: String,
        markdownPresentation: MarkdownDocumentPresentation?
    ) -> Bool {
        guard acceptsEdits else { return false }
        guard self.source != source else { return true }
        storedMarkdownPresentation = markdownPresentation
        self.source = source
        sourceRevision += 1
        saveState = .modified
        return true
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
