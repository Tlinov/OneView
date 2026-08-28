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

    package func rename(from previousURL: URL, to renamedURL: URL) {
        offsets[renamedURL.standardizedFileURL] = offsets.removeValue(
            forKey: previousURL.standardizedFileURL
        )
    }

    package func forget(_ documentURL: URL) {
        offsets[documentURL.standardizedFileURL] = nil
    }
}

/// Сохраняет viewport видимого документа, пока его атомарная замена не готова.
/// Позиция чтения живёт в памяти сессии: возврат к документу продолжается
/// с того же места, новый документ начинается с начала.
@MainActor
final class TextDocumentViewportTransition {
    private let memory: TextDocumentViewportMemory
    private var pendingDocumentID: String?
    private var pendingArrivingURL: URL?
    private var pendingLeavingURL: URL?
    private var captureRevision: UInt64 = 0
    private var captureTask: Task<Void, Never>?
    private var isInvalidated = false

    init(memory: TextDocumentViewportMemory) {
        self.memory = memory
    }

    func prepare(
        documentID: String,
        arriving documentURL: URL,
        leaving previousURL: URL?
    ) -> CGFloat {
        guard !isInvalidated else { return 0 }
        pendingDocumentID = documentID
        pendingArrivingURL = documentURL.standardizedFileURL
        pendingLeavingURL = previousURL?.standardizedFileURL
        return memory.offset(for: documentURL)
    }

    func captureDeparture(documentID: String, scrollTop: CGFloat) -> CGFloat? {
        guard !isInvalidated, pendingDocumentID == documentID else { return nil }
        if let pendingLeavingURL {
            memory.remember(scrollTop, for: pendingLeavingURL)
        }
        pendingLeavingURL = nil
        return pendingArrivingURL.map(memory.offset)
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
        pendingArrivingURL = nil
        pendingLeavingURL = nil
    }

    func discard(documentID: String) {
        guard !isInvalidated else { return }
        guard pendingDocumentID == documentID else { return }
        pendingDocumentID = nil
        pendingArrivingURL = nil
        pendingLeavingURL = nil
    }

    func acceptRenamedURL(from previousURL: URL, to renamedURL: URL) {
        guard !isInvalidated else { return }
        let previousURL = previousURL.standardizedFileURL
        let renamedURL = renamedURL.standardizedFileURL
        if pendingArrivingURL == previousURL { pendingArrivingURL = renamedURL }
        if pendingLeavingURL == previousURL { pendingLeavingURL = renamedURL }
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        captureRevision &+= 1
        captureTask?.cancel()
        captureTask = nil
        pendingDocumentID = nil
        pendingArrivingURL = nil
        pendingLeavingURL = nil
    }
}
