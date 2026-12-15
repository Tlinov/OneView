@preconcurrency import WebKit

extension TextDocumentBridgeCoordinator {
    func receiveSourceChange(_ body: [String: Any], in webView: WKWebView?) {
        guard body["documentID"] as? String == activeDocumentID, editingGate.acceptsSourceChanges,
              let revision = body["revision"] as? Int, revision > lastRendererRevision,
              let document = activeDocument, document.sourceRevision == lastSeenSourceRevision,
              let webView else { return }
        revisionHighWatermark = max(revisionHighWatermark, revision)
        if applyChanges(in: body, to: document) {
            lastRendererRevision = revision
            lastSeenSourceRevision = document.sourceRevision
            return
        }
        let id = activeDocumentID
        Task { [weak self, weak webView] in
            guard let self, let webView, id == activeDocumentID else { return }
            _ = await receiveSnapshot(in: webView, documentID: id, freezing: false, timeout: .seconds(2))
        }
    }

    private func applyChanges(in body: [String: Any], to document: EditableTextDocument) -> Bool {
        guard body["baseRevision"] as? Int == lastRendererRevision,
              let raw = body["changes"] as? [[String: Any]],
              let edits = TextDocumentEdit.decode(raw) else { return false }
        return document.apply(edits, composing: body["composing"] as? Bool == true)
    }

    func synchronizeActiveSource(
        in webView: WKWebView,
        freezing: Bool,
        deadline: PresentationReadinessDeadline
    ) async -> Bool {
        guard let document = activeDocument else { return false }
        if document.sourceRevision != lastSeenSourceRevision, !freezing { return true }
        do {
            let synchronized = try await receiveSnapshot(
                in: webView, documentID: activeDocumentID, freezing: freezing, timeout: deadline.remaining()
            )
            try deadline.check()
            return synchronized
        } catch { return false }
    }

    private func receiveSnapshot(
        in webView: WKWebView, documentID: String, freezing: Bool, timeout: Duration
    ) async -> Bool {
        do {
            let value = try await frameProbe.callAsyncJavaScript(
                "return window.OneViewDocumentBridge.snapshot(documentID, freezing, knownRevision);",
                arguments: ["documentID": documentID, "freezing": freezing, "knownRevision": lastRendererRevision],
                in: webView,
                timeout: timeout
            )
            guard let payload = value as? [String: Any], documentID == activeDocumentID,
                  payload["documentID"] as? String == documentID, let revision = payload["revision"] as? Int,
                  let document = activeDocument else { return false }
            if revision <= lastRendererRevision { return true }
            guard let source = payload["source"] as? String else { return false }
            // An external edit can arrive while WebKit is preparing the snapshot.
            if document.sourceRevision == lastSeenSourceRevision, !document.source.utf8.elementsEqual(source.utf8) {
                guard editingGate.acceptsSourceChanges else { return false }
                _ = document.replaceSource(source, composing: payload["composing"] as? Bool == true)
                lastSeenSourceRevision = document.sourceRevision
            }
            lastRendererRevision = revision
            revisionHighWatermark = max(revisionHighWatermark, revision)
            return true
        } catch { return false }
    }
}
