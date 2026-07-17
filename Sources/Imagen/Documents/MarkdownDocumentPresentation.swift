import Foundation

struct MarkdownDocumentPresentation: Equatable {
    let source: String
    let editingProfile: MarkdownDocumentEditingProfile
}

enum MarkdownDocumentEditingProfile: Equatable {
    case markdown
    case standaloneMermaid(documentPrefix: String, documentSuffix: String)
}
