import UniformTypeIdentifiers

enum TextDocumentFormat: Equatable {
    case markdown
    case mermaid
    case plainText(language: String?)

    static func detect(_ url: URL) -> TextDocumentFormat? {
        let ext = url.pathExtension.lowercased()
        if ["md", "markdown", "mdown", "mkd"].contains(ext) {
            return .markdown
        }
        if ["mmd", "mermaid"].contains(ext) {
            return .mermaid
        }
        if let language = sourceLanguages[ext] {
            return .plainText(language: language)
        }
        guard UTType(filenameExtension: ext)?.conforms(to: .text) == true else {
            return nil
        }
        return .plainText(language: nil)
    }

    var displayName: String {
        switch self {
        case .markdown: "Markdown"
        case .mermaid: "Mermaid"
        case let .plainText(language): language ?? "Текст"
        }
    }

    func documentSource(_ source: String) -> String? {
        switch self {
        case .markdown:
            source
        case .mermaid:
            "```mermaid\n\(source)\n```"
        case .plainText:
            nil
        }
    }

    func source(fromDocumentSource documentSource: String) -> String? {
        switch self {
        case .markdown:
            documentSource
        case .mermaid:
            Self.unwrapMermaidDocument(documentSource)
        case .plainText:
            nil
        }
    }

    private static func unwrapMermaidDocument(_ documentSource: String) -> String? {
        let opening = "```mermaid\n"
        guard documentSource.hasPrefix(opening),
              let closing = documentSource.range(of: "\n```", options: .backwards),
              documentSource[closing.upperBound...].allSatisfy(\.isWhitespace)
        else { return nil }
        let contentStart = documentSource.index(
            documentSource.startIndex,
            offsetBy: opening.count
        )
        return String(documentSource[contentStart ..< closing.lowerBound])
    }

    private static let sourceLanguages: [String: String] = [
        "c": "C", "cc": "C++", "conf": "Конфигурация", "cpp": "C++",
        "css": "CSS", "csv": "CSV", "go": "Go", "h": "C", "hpp": "C++",
        "html": "HTML", "ini": "Конфигурация", "java": "Java", "js": "JavaScript",
        "json": "JSON", "jsonc": "JSON", "jsx": "JSX", "kt": "Kotlin",
        "log": "Журнал", "lua": "Lua", "php": "PHP", "plist": "Property List",
        "py": "Python", "rb": "Ruby", "rs": "Rust", "sh": "Shell", "sql": "SQL",
        "swift": "Swift", "toml": "TOML", "ts": "TypeScript", "tsx": "TSX",
        "tsv": "TSV", "txt": "Текст", "xml": "XML", "yaml": "YAML", "yml": "YAML",
        "zsh": "Shell",
    ]
}
