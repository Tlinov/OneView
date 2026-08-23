import Foundation

package enum TextDocumentPresentationProfile: Equatable {
    case markdown
    case mermaid
    case source(TextDocumentSyntax)
}
