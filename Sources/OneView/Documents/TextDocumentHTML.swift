import Foundation

enum TextDocumentHTML {
    static func shell() throws -> String {
        try String(contentsOf: shellURL(), encoding: .utf8)
    }

    static func shellURL() throws -> URL {
        try DocumentRendererResource.url(named: "text-document-shell.html")
    }

    static func failurePage(message: String) -> String {
        let escaped = message
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return """
        <meta name="color-scheme" content="light dark">
        <body style="margin:0;padding:72px;font:14px -apple-system;
          background:#f7f7f5;color:#202124">\(escaped)</body>
        <style>@media(prefers-color-scheme:dark){body{background:#202124!important;color:#f1f1ef!important}}</style>
        """
    }
}
