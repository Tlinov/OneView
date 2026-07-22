import Foundation

@MainActor
final class EditableTextDocument: ObservableObject {
    typealias AsyncWriter = @Sendable (_ snapshot: String, _ url: URL) async throws -> Void

    enum SaveState: Equatable {
        case saved
        case modified
        case saving
        case failed(String)
    }

    private struct SaveResult {
        let sequence: Int
        let sourceRevision: Int
        let errorDescription: String?

        var succeeded: Bool {
            errorDescription == nil
        }
    }

    private(set) var url: URL
    let format: TextDocumentFormat

    func acceptRenamedURL(_ renamedURL: URL) {
        url = renamedURL
    }

    @Published private(set) var source: String
    @Published private(set) var saveState: SaveState = .saved
    @Published private(set) var acceptsEdits = true
    private let writer: AsyncWriter
    private(set) var sourceRevision = 0
    private var saveSequence = 0
    private var saveTask: Task<SaveResult, Never>?
    private var writeTail: Task<SaveResult, Never>?

    init(url: URL, format: TextDocumentFormat, source: String, writer: AsyncWriter? = nil) {
        self.url = url
        self.format = format
        self.source = source
        self.writer = writer ?? Self.atomicWriter
    }

    var documentSource: String? {
        format.documentSource(source)
    }

    var markdownPresentation: MarkdownDocumentPresentation? {
        format.markdownPresentation(source)
    }

    var isModified: Bool {
        if case .modified = saveState { return true }
        if case .failed = saveState { return true }
        return false
    }

    @discardableResult
    func replaceSource(_ source: String) -> Bool {
        guard acceptsEdits else { return false }
        guard self.source != source else { return true }
        self.source = source
        sourceRevision += 1
        saveState = .modified
        return true
    }

    @discardableResult
    func replaceDocumentSource(_ documentSource: String) -> Bool {
        guard let source = format.source(fromDocumentSource: documentSource) else { return false }
        return replaceSource(source)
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
        let previous = writeTail
        saveSequence += 1
        let sequence = saveSequence
        saveState = .saving
        let task = Task.detached(priority: .userInitiated) {
            _ = await previous?.value
            do {
                try await writer(snapshot, url)
                return SaveResult(
                    sequence: sequence, sourceRevision: snapshotRevision, errorDescription: nil
                )
            } catch {
                return SaveResult(
                    sequence: sequence,
                    sourceRevision: snapshotRevision,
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
            saveState = sourceRevision == result.sourceRevision ? .saved : .modified
        }
    }

    private nonisolated static func atomicWriter(_ snapshot: String, _ url: URL) async throws {
        try await TextDocumentLoader.save(snapshot, to: url)
    }
}
