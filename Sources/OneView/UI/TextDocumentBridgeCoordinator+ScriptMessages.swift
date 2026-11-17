import WebKit

extension TextDocumentBridgeCoordinator {
    func receiveScriptMessage(_ message: WKScriptMessage) {
        guard message.name == Self.messageHandlerName,
              let body = message.body as? [String: Any],
              let kind = body["kind"] as? String
        else { return }
        switch kind {
        case "runtimeReady":
            receiveRuntimeReady(body, in: message.webView)
        case "runtimeFailed":
            finishRuntimeFailure(TextDocumentBridgeError.failed(
                code: TextDocumentBridge.stableDiagnosticCode(
                    body["code"] as? String ?? "runtime_failed"
                )
            ))
        default:
            receiveDocumentEvent(kind, body: body, in: message.webView)
        }
    }

    private func receiveDocumentEvent(_ kind: String, body: [String: Any], in webView: WKWebView?) {
        switch kind {
        case "documentFocusChanged":
            guard let documentID = body["documentID"] as? String, documentID == activeDocumentID else { return }
            (webView as? TextDocumentWebView)?.updateDocumentFocus(
                body["focused"] as? Bool == true,
                documentID: documentID
            )
        case "compositionEnded":
            if body["documentID"] as? String == activeDocumentID { compositionEnded() }
        case "sourceChanged":
            receiveSourceChange(body, in: webView)
        case "visibleDocumentChanged":
            editingGate.reconcile(in: webView)
        case "diagramMenu":
            diagramActions.presentMenu(
                from: body,
                expectedDocumentID: activeDocumentID,
                in: webView
            )
        case "referenceMenu":
            referenceNavigator.presentMenu(
                from: body, expectedDocumentID: activeDocumentID, documentRoot: loadedBaseURL, in: webView
            )
        case "referenceActivated":
            referenceNavigator.activate(
                body,
                expectedDocumentID: activeDocumentID,
                documentRoot: loadedBaseURL
            )
        default:
            break
        }
    }
}
