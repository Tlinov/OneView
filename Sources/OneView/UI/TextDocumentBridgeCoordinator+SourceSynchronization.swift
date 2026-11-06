@preconcurrency import WebKit

extension TextDocumentBridgeCoordinator {
    func synchronizeActiveSource(
        in webView: WKWebView,
        modelSource: String,
        modelSourceRevision: Int,
        freezing: Bool,
        deadline: PresentationReadinessDeadline
    ) async -> Bool {
        let hasNewModelSource = !expectsSourceEcho && modelSourceRevision != lastSeenSourceRevision
        if hasNewModelSource, !freezing {
            return true
        }
        let documentID = activeDocumentID
        do {
            let value = try await frameProbe.evaluateJavaScript(
                """
                (() => {
                  const bridge = window.OneViewDocumentBridge;
                  if (!bridge || typeof bridge.inspect !== 'function') return null;
                  const state = bridge.inspect();
                  if (state.visibleDocumentID !== "\(documentID)") return null;
                  return {
                    documentID: state.visibleDocumentID,
                    source: \(freezing) ? bridge.setEditingEnabled(false).source : state.source
                  };
                })()
                """,
                in: webView,
                timeout: deadline.remaining()
            )
            try deadline.check()
            guard let payload = value as? [String: Any],
                  documentID == activeDocumentID,
                  payload["documentID"] as? String == documentID,
                  let source = payload["source"] as? String
            else { return false }
            if hasNewModelSource || (!freezing && source == modelSource) {
                return true
            }
            guard editingGate.acceptsSourceChanges, replaceSource(source) else { return false }
            expectsSourceEcho = true
            return true
        } catch {
            return false
        }
    }
}
