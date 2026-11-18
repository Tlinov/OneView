import Foundation

package enum TextDocumentViewMode: String {
    case automatic, source
}

package enum TextDocumentPresentationProfile: Equatable {
    case markdown
    case mermaid
    case source(TextDocumentSyntax)
}
