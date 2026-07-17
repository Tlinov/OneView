import Foundation

@MainActor
final class EditableTextDocument: ObservableObject {
    enum Presentation: String, CaseIterable, Identifiable {
        case document
        case source

        var id: Self {
            self
        }
    }

    enum SaveState: Equatable {
        case saved
        case modified
        case saving
        case failed(String)
    }

    let url: URL
    let format: TextDocumentFormat
    @Published private(set) var source: String
    @Published var presentation: Presentation
    @Published private(set) var saveState: SaveState = .saved
    private var saveTask: Task<Void, Never>?

    init(url: URL, format: TextDocumentFormat, source: String) {
        self.url = url
        self.format = format
        self.source = source
        presentation = format.previewSource(source) == nil ? .source : .document
    }

    var previewSource: String? {
        format.previewSource(source)
    }

    var isModified: Bool {
        if case .modified = saveState { return true }
        if case .failed = saveState { return true }
        return false
    }

    func replaceSource(_ source: String) {
        guard self.source != source else { return }
        self.source = source
        saveState = .modified
    }

    func save() {
        saveTask?.cancel()
        let snapshot = source
        let url = url
        saveState = .saving
        saveTask = Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try Data(snapshot.utf8).write(to: url, options: .atomic)
                }.value
                guard let self, !Task.isCancelled else { return }
                saveState = source == snapshot ? .saved : .modified
            } catch {
                guard let self, !Task.isCancelled else { return }
                saveState = .failed(error.localizedDescription)
            }
        }
    }
}

enum TextDocumentLoader {
    static func load(_ url: URL) async throws -> (TextDocumentFormat, String) {
        guard let format = TextDocumentFormat.detect(url) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let source = try await Task.detached(priority: .userInitiated) {
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            return try decode(data)
        }.value
        return (format, source)
    }

    private static func decode(_ data: Data) throws -> String {
        for encoding in [String.Encoding.utf8, .utf16, .utf16LittleEndian, .utf16BigEndian] {
            if let source = String(data: data, encoding: encoding) {
                return source
            }
        }
        throw CocoaError(.fileReadInapplicableStringEncoding)
    }
}
