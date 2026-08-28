import WebKit

extension TextDocumentBridgeCoordinator {
    func applyFormatting(
        _ command: TextDocumentFormattingCommand,
        in webView: TextDocumentWebView,
        deadline: PresentationReadinessDeadline
    ) async throws -> Bool {
        guard editingGate.acceptsSourceChanges, !activeDocumentID.isEmpty else { return false }
        let value: Any?
        do {
            value = try await frameProbe.callAsyncJavaScript(
                TextDocumentBridge.formattingScript,
                arguments: [
                    "command": command.rawValue,
                    "documentID": activeDocumentID,
                ],
                in: webView,
                timeout: deadline.remaining(timedOutAs: TextDocumentBridgeError.timedOut)
            )
            try deadline.check(timedOutAs: TextDocumentBridgeError.timedOut)
        } catch PresentationPreparationError.timedOut {
            throw TextDocumentBridgeError.timedOut
        }
        guard let envelope = value as? [String: Any] else {
            throw TextDocumentBridgeError.invalidResponse
        }
        guard envelope["ok"] as? Bool == true else {
            throw TextDocumentBridgeError.failed(
                code: TextDocumentBridge.stableDiagnosticCode(envelope["errorCode"] as? String)
            )
        }
        guard let result = envelope["result"] as? [String: Any],
              let applied = result["applied"] as? Bool
        else { throw TextDocumentBridgeError.invalidResponse }
        return applied
    }
}
