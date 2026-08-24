import WebKit

/// Session owner for Markdown reading positions. It outlives the WKWebView
/// branch, so md → media → md restores the same viewport.
@MainActor
package final class TextDocumentViewportMemory {
    private var offsets: [URL: CGFloat] = [:]

    package init() {}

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
final class TextDocumentViewportTransition {
    private let memory: TextDocumentViewportMemory
    private var pendingDocumentID: String?
    private var pendingRestoreOffset: CGFloat = 0
    private weak var webView: WKWebView?
    private var captureRevision: UInt64 = 0
    private var captureTask: Task<Void, Never>?
    private var isInvalidated = false

    init(memory: TextDocumentViewportMemory) {
        self.memory = memory
    }

    func prepare(
        documentID: String,
        arriving documentURL: URL,
        leaving previousURL: URL?,
        in webView: WKWebView
    ) {
        guard !isInvalidated else { return }
        pendingDocumentID = documentID
        pendingRestoreOffset = memory.offset(for: documentURL)
        self.webView = webView
        guard let previousURL else { return }
        capture(documentURL: previousURL, in: webView)
    }

    func capture(documentURL: URL, in webView: WKWebView) {
        guard !isInvalidated else { return }
        captureRevision &+= 1
        let revision = captureRevision
        captureTask?.cancel()
        let memory = memory
        guard let webView = webView as? TextDocumentWebView else { return }
        captureTask = Task { @MainActor [weak self, weak webView] in
            guard let self else { return }
            defer {
                if captureRevision == revision { captureTask = nil }
            }
            guard let offset = await webView?.captureViewport()?.scrollOffset.y,
                  !Task.isCancelled,
                  !isInvalidated,
                  captureRevision == revision
            else { return }
            memory.remember(offset, for: documentURL)
        }
    }

    func acceptCommit(documentID: String) {
        guard !isInvalidated else { return }
        guard pendingDocumentID == documentID else { return }
        pendingDocumentID = nil
        let offset = pendingRestoreOffset
        pendingRestoreOffset = 0
        if let webView = webView as? TextDocumentWebView {
            webView.acceptDocumentViewportCommit(scrollOffset: offset)
        } else {
            webView?.setMagnification(1, centeredAt: .zero)
        }
    }

    func discard(documentID: String) {
        guard !isInvalidated else { return }
        guard pendingDocumentID == documentID else { return }
        pendingDocumentID = nil
        pendingRestoreOffset = 0
        webView = nil
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        captureRevision &+= 1
        captureTask?.cancel()
        captureTask = nil
        pendingDocumentID = nil
        pendingRestoreOffset = 0
        webView = nil
    }
}
