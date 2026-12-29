@preconcurrency import WebKit

extension TextDocumentBridgeCoordinator {
    @MainActor
    final class SourceRepair {
        let documentID: String
        weak var webView: WKWebView?
        var targetRevision: Int

        init(_ documentID: String, in webView: WKWebView, through revision: Int) {
            self.documentID = documentID
            self.webView = webView
            targetRevision = revision
        }
    }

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
        // While the full source crosses the process boundary, later deltas
        // may also be missing their base. Only the newest revision matters.
        if let repair = pendingSourceRepair, repair.documentID == activeDocumentID, repair.webView === webView {
            repair.targetRevision = max(repair.targetRevision, revision)
            return
        }
        let repair = SourceRepair(activeDocumentID, in: webView, through: revision)
        pendingSourceRepair = repair
        Task { [weak self] in await self?.repairSource(repair) }
    }

    private func repairSource(_ repair: SourceRepair) async {
        defer { if pendingSourceRepair === repair { pendingSourceRepair = nil } }
        while pendingSourceRepair === repair, lastRendererRevision < repair.targetRevision {
            guard repair.documentID == activeDocumentID, editingGate.acceptsSourceChanges,
                  let webView = repair.webView, activeDocument?.sourceRevision == lastSeenSourceRevision
            else { return }
            let target = repair.targetRevision, known = lastRendererRevision
            _ = await receiveSnapshot(
                in: webView, documentID: repair.documentID, freezing: false, timeout: .seconds(2), repair: repair
            )
            // Catch up after a partial answer or another edit during the
            // request. A stale or failed reply alone must not trigger a loop.
            if known == lastRendererRevision, target == repair.targetRevision { return }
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
        in webView: WKWebView, documentID: String, freezing: Bool, timeout: Duration,
        repair: SourceRepair? = nil
    ) async -> Bool {
        do {
            let value = try await frameProbe.callAsyncJavaScript(
                "return window.OneViewDocumentBridge.snapshot(documentID, freezing, knownRevision);",
                arguments: ["documentID": documentID, "freezing": freezing, "knownRevision": lastRendererRevision],
                in: webView,
                timeout: timeout
            )
            guard repair == nil || pendingSourceRepair === repair,
                  let payload = value as? [String: Any], documentID == activeDocumentID,
                  payload["documentID"] as? String == documentID, let revision = payload["revision"] as? Int,
                  let document = activeDocument else { return false }
            if revision <= lastRendererRevision { return true }
            guard let source = payload["source"] as? String else { return false }
            // An external edit can arrive while WebKit is preparing the snapshot.
            if document.sourceRevision == lastSeenSourceRevision {
                if editingGate.acceptsSourceChanges {
                    // replaceSource already checks byte equality.
                    _ = document.replaceSource(source, composing: payload["composing"] as? Bool == true)
                    lastSeenSourceRevision = document.sourceRevision
                } else if !document.source.utf8.elementsEqual(source.utf8) {
                    return false
                }
            }
            lastRendererRevision = revision
            revisionHighWatermark = max(revisionHighWatermark, revision)
            return true
        } catch { return false }
    }
}
