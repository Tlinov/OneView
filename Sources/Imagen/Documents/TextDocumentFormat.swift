import UniformTypeIdentifiers

enum TextDocumentFormat: Equatable {
    case markdown
    case mermaid
    case plainText(language: String?)

    static func detect(_ url: URL) -> TextDocumentFormat? {
        let ext = url.pathExtension.lowercased()
        if let explicitFormat = detectExplicit(filenameExtension: ext) { return explicitFormat }
        guard UTType(filenameExtension: ext)?.conforms(to: .text) == true else {
            return nil
        }
        return .plainText(language: nil)
    }

    static func detectExplicit(filenameExtension ext: String) -> TextDocumentFormat? {
        if markdownExtensions.contains(ext) { return .markdown }
        if mermaidExtensions.contains(ext) { return .mermaid }
        return sourceLanguages[ext].map { .plainText(language: $0) }
    }

    static let explicitFilenameExtensions = Set(sourceLanguages.keys)
        .union(markdownExtensions)
        .union(mermaidExtensions)

    var displayName: String {
        switch self {
        case .markdown: "Markdown"
        case .mermaid: "Mermaid"
        case let .plainText(language): language ?? "Текст"
        }
    }

    func markdownPresentation(_ source: String) -> MarkdownDocumentPresentation? {
        switch self {
        case .markdown:
            MarkdownDocumentPresentation(source: source, editingProfile: .markdown)
        case .mermaid:
            Self.mermaidPresentation(source)
        case .plainText:
            nil
        }
    }

    private static func mermaidPresentation(_ source: String) -> MarkdownDocumentPresentation {
        let longestRun = source.split(separator: "`", omittingEmptySubsequences: false)
            .dropLast()
            .reduce(into: (current: 0, longest: 0)) { state, segment in
                if segment.isEmpty {
                    state.current += 1
                    state.longest = max(state.longest, state.current)
                } else {
                    state.current = 1
                    state.longest = max(state.longest, 1)
                }
            }
            .longest
        let fence = String(repeating: "`", count: max(3, longestRun + 1))
        let prefix = "\(fence)mermaid\n"
        let suffix = "\n\(fence)"
        return MarkdownDocumentPresentation(
            source: prefix + source + suffix,
            editingProfile: .standaloneMermaid(
                documentPrefix: prefix,
                documentSuffix: suffix
            )
        )
    }

    private static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd"]
    private static let mermaidExtensions: Set<String> = ["mmd", "mermaid"]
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
