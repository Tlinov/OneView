import Foundation

struct MarkdownDocumentPresentation: Equatable {
    let source: String
    let editingProfile: MarkdownDocumentEditingProfile
}

enum MarkdownDocumentEditingProfile: Equatable {
    case markdown
    case standaloneMermaid(documentPrefix: String, documentSuffix: String)

    func authoredSource(from documentSource: String) -> String? {
        switch self {
        case .markdown:
            return documentSource
        case let .standaloneMermaid(documentPrefix, documentSuffix):
            guard documentSource.hasPrefix(documentPrefix),
                  documentSource.hasSuffix(documentSuffix),
                  documentSource.count >= documentPrefix.count + documentSuffix.count
            else { return nil }
            return String(
                documentSource.dropFirst(documentPrefix.count).dropLast(documentSuffix.count)
            )
        }
    }
}
