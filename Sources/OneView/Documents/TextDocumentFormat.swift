import UniformTypeIdentifiers

enum TextDocumentSyntax: String, CaseIterable, Equatable {
    case plain
    case cLanguage = "c"
    case cpp
    case css
    case csv
    case goLanguage = "go"
    case html
    case properties
    case java
    case javascript
    case json
    case jsx
    case kotlin
    case log
    case lua
    case php
    case plist
    case python
    case ruby
    case rust
    case shell
    case sql
    case swift
    case toml
    case typescript
    case tsx
    case tsv
    case xml
    case yaml

    var displayName: String {
        switch self {
        case .plain: "Текст"
        case .cLanguage: "C"
        case .cpp: "C++"
        case .css: "CSS"
        case .csv: "CSV"
        case .goLanguage: "Go"
        case .html: "HTML"
        case .properties: "Конфигурация"
        case .java: "Java"
        case .javascript: "JavaScript"
        case .json: "JSON"
        case .jsx: "JSX"
        case .kotlin: "Kotlin"
        case .log: "Журнал"
        case .lua: "Lua"
        case .php: "PHP"
        case .plist: "Property List"
        case .python: "Python"
        case .ruby: "Ruby"
        case .rust: "Rust"
        case .shell: "Shell"
        case .sql: "SQL"
        case .swift: "Swift"
        case .toml: "TOML"
        case .typescript: "TypeScript"
        case .tsx: "TSX"
        case .tsv: "TSV"
        case .xml: "XML"
        case .yaml: "YAML"
        }
    }

    var wrapsLines: Bool {
        switch self {
        case .plain, .log:
            true
        default:
            false
        }
    }
}

enum TextDocumentFormat: Equatable {
    case markdown
    case mermaid
    case source(TextDocumentSyntax)

    static func detect(_ url: URL) -> TextDocumentFormat? {
        let ext = url.pathExtension.lowercased()
        if let explicitFormat = detectExplicit(filenameExtension: ext) { return explicitFormat }
        guard UTType(filenameExtension: ext)?.conforms(to: .text) == true else {
            return nil
        }
        return .source(.plain)
    }

    static func detectExplicit(filenameExtension ext: String) -> TextDocumentFormat? {
        if markdownExtensions.contains(ext) { return .markdown }
        if mermaidExtensions.contains(ext) { return .mermaid }
        return sourceSyntaxes[ext].map(source)
    }

    static let explicitFilenameExtensions = Set(sourceSyntaxes.keys)
        .union(markdownExtensions)
        .union(mermaidExtensions)

    var displayName: String {
        switch self {
        case .markdown: "Markdown"
        case .mermaid: "Mermaid"
        case let .source(syntax): syntax.displayName
        }
    }

    var presentationProfile: TextDocumentPresentationProfile {
        switch self {
        case .markdown: .markdown
        case .mermaid: .mermaid
        case let .source(syntax): .source(syntax)
        }
    }

    private static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd"]
    private static let mermaidExtensions: Set<String> = ["mmd", "mermaid"]
    private static let sourceSyntaxes: [String: TextDocumentSyntax] = [
        "c": .cLanguage, "cc": .cpp, "conf": .properties, "cpp": .cpp,
        "css": .css, "csv": .csv, "go": .goLanguage, "h": .cLanguage, "hpp": .cpp,
        "html": .html, "ini": .properties, "java": .java, "js": .javascript,
        "json": .json, "jsonc": .json, "jsx": .jsx, "kt": .kotlin,
        "log": .log, "lua": .lua, "php": .php, "plist": .plist,
        "py": .python, "rb": .ruby, "rs": .rust, "sh": .shell, "sql": .sql,
        "swift": .swift, "toml": .toml, "ts": .typescript, "tsx": .tsx,
        "tsv": .tsv, "txt": .plain, "xml": .xml, "yaml": .yaml, "yml": .yaml,
        "zsh": .shell,
    ]
}
