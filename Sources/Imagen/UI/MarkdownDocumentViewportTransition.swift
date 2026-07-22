import WebKit

/// Сохраняет viewport видимого документа, пока его атомарная замена не готова.
/// Позиция чтения живёт в памяти сессии: возврат к документу продолжается
/// с того же места, новый документ начинается с начала.
@MainActor
final class MarkdownDocumentViewportTransition {
    private var pendingDocumentID: String?
    private var pendingRestoreOffset: CGFloat = 0
    private weak var webView: WKWebView?
    private var rememberedOffsets: [URL: CGFloat] = [:]

    func prepare(
        documentID: String,
        arriving documentURL: URL,
        leaving previousURL: URL?,
        in webView: WKWebView
    ) {
        pendingDocumentID = documentID
        pendingRestoreOffset = rememberedOffsets[documentURL] ?? 0
        self.webView = webView
        guard let previousURL else { return }
        webView.evaluateJavaScript("window.scrollY") { [weak self] value, _ in
            guard let self, let offset = value as? Double else { return }
            rememberedOffsets[previousURL] = offset
        }
    }

    func acceptCommit(documentID: String) {
        guard pendingDocumentID == documentID else { return }
        pendingDocumentID = nil
        let offset = pendingRestoreOffset
        pendingRestoreOffset = 0
        webView?.setMagnification(1, centeredAt: .zero)
        webView?.evaluateJavaScript(
            "window.scrollTo(0, \(Int(offset)))",
            completionHandler: nil
        )
    }
}
