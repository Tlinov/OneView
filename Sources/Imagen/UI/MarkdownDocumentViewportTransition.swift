import WebKit

/// Сохраняет viewport видимого документа, пока его атомарная замена не готова,
/// и сбрасывает масштаб/прокрутку уже у принятой новой версии.
@MainActor
final class MarkdownDocumentViewportTransition {
    private var pendingDocumentID: String?
    private weak var webView: WKWebView?

    func prepare(documentID: String, in webView: WKWebView) {
        pendingDocumentID = documentID
        self.webView = webView
    }

    func acceptCommit(documentID: String) {
        guard pendingDocumentID == documentID else { return }
        pendingDocumentID = nil
        webView?.setMagnification(1, centeredAt: .zero)
        webView?.evaluateJavaScript("window.scrollTo(0, 0)", completionHandler: nil)
    }
}
