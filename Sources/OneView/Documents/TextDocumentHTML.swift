import Foundation

enum TextDocumentHTML {
    static func shell() throws -> String {
        try String(contentsOf: shellURL(), encoding: .utf8)
            .replacingOccurrences(
                of: "{{ONEVIEW_DOCUMENT_LABEL}}",
                with: escapedAttribute(OneViewL10n.string("text.document"))
            )
    }

    static func shellURL() throws -> URL {
        try DocumentRendererResource.url(named: "text-document-shell.html")
    }

    private static func escapedAttribute(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
