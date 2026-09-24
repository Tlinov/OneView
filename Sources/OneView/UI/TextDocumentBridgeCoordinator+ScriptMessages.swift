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
        case "documentFocusChanged":
            guard let documentID = body["documentID"] as? String, documentID == activeDocumentID else { return }
            (message.webView as? TextDocumentWebView)?.updateDocumentFocus(
                body["focused"] as? Bool == true,
                documentID: documentID
            )
        case "sourceChanged":
            receiveSourceChange(body, in: message.webView)
        case "visibleDocumentChanged":
            editingGate.reconcile(in: message.webView)
        case "diagramMenu":
            diagramActions.presentMenu(
                from: body,
                expectedDocumentID: activeDocumentID,
                in: message.webView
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
