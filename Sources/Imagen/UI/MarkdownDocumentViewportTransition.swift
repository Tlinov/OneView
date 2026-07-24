import WebKit

/// Session owner for Markdown reading positions. It outlives the WKWebView
/// branch, so md → media → md restores the same viewport.
@MainActor
final class MarkdownDocumentViewportMemory {
    private var offsets: [URL: CGFloat] = [:]

    func offset(for documentURL: URL) -> CGFloat {
        offsets[documentURL.standardizedFileURL] ?? 0
    }

    func remember(_ offset: CGFloat, for documentURL: URL) {
        offsets[documentURL.standardizedFileURL] = max(offset, 0)
    }
}

/// Сохраняет viewport видимого документа, пока его атомарная замена не готова.
/// Позиция чтения живёт в памяти сессии: возврат к документу продолжается
/// с того же места, новый документ начинается с начала.
@MainActor
final class MarkdownDocumentViewportTransition {
    private let memory: MarkdownDocumentViewportMemory
    private var pendingDocumentID: String?
    private var pendingRestoreOffset: CGFloat = 0
    private weak var webView: WKWebView?

    init(memory: MarkdownDocumentViewportMemory) {
        self.memory = memory
    }

    func prepare(
        documentID: String,
        arriving documentURL: URL,
        leaving previousURL: URL?,
        in webView: WKWebView
    ) {
        pendingDocumentID = documentID
        pendingRestoreOffset = memory.offset(for: documentURL)
        self.webView = webView
        guard let previousURL else { return }
        capture(documentURL: previousURL, in: webView)
    }

    func capture(documentURL: URL, in webView: WKWebView) {
        let memory = memory
        webView.evaluateJavaScript("window.scrollY") { value, _ in
            guard let offset = value as? Double else { return }
            Task { @MainActor in
                memory.remember(offset, for: documentURL)
            }
        }
    }

    func acceptCommit(documentID: String) {
        guard pendingDocumentID == documentID else { return }
        pendingDocumentID = nil
        let offset = pendingRestoreOffset
        pendingRestoreOffset = 0
        if let webView = webView as? NavigationAwareMarkdownWebView {
            webView.acceptDocumentViewportCommit(scrollOffset: offset)
        } else {
            webView?.setMagnification(1, centeredAt: .zero)
            webView?.evaluateJavaScript(
                "window.scrollTo(0, \(Int(offset)))",
                completionHandler: nil
            )
        }
    }
}
