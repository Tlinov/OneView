import Foundation

package enum TextDocumentSyntax: String, CaseIterable, Equatable {
    case plain
    case bibtex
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
    case latex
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

    package var displayName: String {
        switch self {
        case .plain: OneViewL10n.string("format.text.plain")
        case .bibtex: "BibTeX"
        case .cLanguage: "C"
        case .cpp: "C++"
        case .css: "CSS"
        case .csv: "CSV"
        case .goLanguage: "Go"
        case .html: "HTML"
        case .properties: OneViewL10n.string("format.text.properties")
        case .java: "Java"
        case .javascript: "JavaScript"
        case .json: "JSON"
        case .jsx: "JSX"
        case .kotlin: "Kotlin"
        case .latex: "LaTeX"
        case .log: OneViewL10n.string("format.text.log")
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
        case .plain, .log, .latex, .bibtex:
            true
        default:
            false
        }
    }
}

package enum TextDocumentFormat: Equatable {
    case markdown
    case mermaid
    case source(TextDocumentSyntax)

    static func detect(_ url: URL) -> TextDocumentFormat? {
        detectExplicit(filenameExtension: url.pathExtension)
    }

    static func detectExplicit(filenameExtension ext: String) -> TextDocumentFormat? {
        guard let definition = SupportedFormatsCatalog.definition(for: ext),
              definition.category == .text,
              let syntax = definition.textSyntax
        else { return nil }
        switch syntax {
        case "markdown":
            return .markdown
        case "mermaid":
            return .mermaid
        default:
            return TextDocumentSyntax(rawValue: syntax).map(source)
        }
    }

    static let explicitFilenameExtensions = SupportedFormatsCatalog.extensions(in: [.text])

    package var displayName: String {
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
}
