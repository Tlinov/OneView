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
        case "scrollMetrics":
            receiveScrollMetrics(body)
        case "gutterGeometry":
            receiveGutterGeometry(body, in: message.webView)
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
            if body["documentID"] as? String == activeDocumentID { activeDocument?.scheduleAutosave() }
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

    private func receiveScrollMetrics(_ body: [String: Any]) {
        guard let offsetY = (body["offsetY"] as? NSNumber)?.doubleValue,
              let contentHeight = (body["contentHeight"] as? NSNumber)?.doubleValue,
              let visibleHeight = (body["visibleHeight"] as? NSNumber)?.doubleValue
        else { return }
        scrollIndicator.update(
            MinimalScrollMetrics(
                contentOffsetY: offsetY,
                contentHeight: contentHeight,
                visibleHeight: visibleHeight
            ),
            userScrolled: body["userScrolled"] as? Bool == true
        )
    }

    private func receiveGutterGeometry(_ body: [String: Any], in webView: WKWebView?) {
        guard let textWebView = webView as? TextDocumentWebView else { return }
        guard let rect = body["rect"] as? [String: Any],
              let left = (rect["left"] as? NSNumber)?.doubleValue,
              let top = (rect["top"] as? NSNumber)?.doubleValue,
              let width = (rect["width"] as? NSNumber)?.doubleValue,
              let height = (rect["height"] as? NSNumber)?.doubleValue,
              width > 0, height > 0
        else {
            textWebView.updateGutterBounds(nil)
            return
        }
        textWebView.updateGutterBounds(CGRect(x: left, y: top, width: width, height: height))
    }
}
