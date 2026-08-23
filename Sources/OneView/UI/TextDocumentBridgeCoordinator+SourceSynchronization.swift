@preconcurrency import WebKit

extension TextDocumentBridgeCoordinator {
    func synchronizeActiveSource(
        in webView: WKWebView,
        modelSource: String,
        modelSourceRevision: Int,
        deadline: PresentationReadinessDeadline
    ) async -> Bool {
        if !expectsSourceEcho, modelSourceRevision != lastSeenSourceRevision {
            return true
        }
        do {
            let value = try await frameProbe.evaluateJavaScript(
                """
                (() => {
                  const bridge = window.OneViewDocumentBridge;
                  if (!bridge || typeof bridge.inspect !== 'function') return null;
                  const state = bridge.inspect();
                  return {
                    documentID: state.visibleDocumentID || '',
                    source: state.source
                  };
                })()
                """,
                in: webView,
                timeout: deadline.remaining()
            )
            try deadline.check()
            guard let payload = value as? [String: Any],
                  payload["documentID"] as? String == activeDocumentID,
                  let source = payload["source"] as? String
            else { return false }
            guard source != modelSource else { return true }
            guard editingGate.acceptsSourceChanges else { return false }
            guard replaceSource(source) else { return false }
            expectsSourceEcho = true
            return true
        } catch {
            return false
        }
    }
}
