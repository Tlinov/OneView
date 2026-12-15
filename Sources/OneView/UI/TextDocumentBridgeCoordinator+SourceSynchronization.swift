@preconcurrency import WebKit

extension TextDocumentBridgeCoordinator {
    func receiveSourceChange(_ body: [String: Any], in webView: WKWebView?) {
        guard body["documentID"] as? String == activeDocumentID, editingGate.acceptsSourceChanges,
              let revision = body["revision"] as? Int, revision > lastRendererRevision,
              let webView else { return }
        revisionHighWatermark = max(revisionHighWatermark, revision + 1)
        expectsSourceEcho = true
        if applyChanges(in: body) {
            lastRendererRevision = revision
            return
        }
        expectsSourceEcho = false
        let id = activeDocumentID
        Task { [weak self, weak webView] in
            guard let self, let webView, id == activeDocumentID else { return }
            _ = await receiveSnapshot(in: webView, documentID: id, freezing: false, timeout: .seconds(2))
        }
    }

    private func applyChanges(in body: [String: Any]) -> Bool {
        guard body["baseRevision"] as? Int == lastRendererRevision,
              let raw = body["changes"] as? [[String: Any]] else { return false }
        let edits = raw.compactMap(TextDocumentEdit.init(message:))
        return edits.count == raw.count && applyEdits(edits, body["composing"] as? Bool == true)
    }

    func synchronizeActiveSource(
        in webView: WKWebView,
        modelSource: String,
        modelSourceRevision: Int,
        freezing: Bool,
        deadline: PresentationReadinessDeadline
    ) async -> Bool {
        let externalEdit = !expectsSourceEcho && modelSourceRevision != lastSeenSourceRevision
        if externalEdit, !freezing { return true }
        do {
            let synchronized = try await receiveSnapshot(
                in: webView, documentID: activeDocumentID, freezing: freezing, timeout: deadline.remaining(),
                keepModel: externalEdit, modelSource: modelSource
            )
            try deadline.check()
            return synchronized
        } catch { return false }
    }

    private func receiveSnapshot(
        in webView: WKWebView, documentID: String, freezing: Bool, timeout: Duration,
        keepModel: Bool = false, modelSource: String? = nil
    ) async -> Bool {
        do {
            let value = try await frameProbe.callAsyncJavaScript(
                "return window.OneViewDocumentBridge.snapshot(documentID, freezing);",
                arguments: ["documentID": documentID, "freezing": freezing], in: webView, timeout: timeout
            )
            guard let payload = value as? [String: Any], documentID == activeDocumentID,
                  payload["documentID"] as? String == documentID, let revision = payload["revision"] as? Int,
                  let source = payload["source"] as? String else { return false }
            if revision < lastRendererRevision { return true }
            if !keepModel, modelSource.map({ !$0.utf8.elementsEqual(source.utf8) }) ?? true {
                let composing = payload["composing"] as? Bool == true
                guard editingGate.acceptsSourceChanges else { return false }
                expectsSourceEcho = true
                guard replaceSource(source, composing) else {
                    expectsSourceEcho = false
                    return false
                }
            }
            lastRendererRevision = revision
            revisionHighWatermark = max(revisionHighWatermark, revision)
            return true
        } catch { return false }
    }
}
