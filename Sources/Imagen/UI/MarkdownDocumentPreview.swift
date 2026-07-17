import AppKit
import SwiftUI
import WebKit

struct MarkdownDocumentPreview: NSViewRepresentable {
    let source: String
    let baseURL: URL
    let replaceSource: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(replaceSource: replaceSource)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.setURLSchemeHandler(
            DocumentRendererAssetSchemeHandler(),
            forURLScheme: DocumentRendererAssetSchemeHandler.scheme
        )
        configuration.userContentController.add(
            context.coordinator,
            name: Coordinator.messageHandlerName
        )
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.allowsMagnification = true
        view.setValue(false, forKey: "drawsBackground")
        return view
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.replaceSource = replaceSource
        context.coordinator.update(webView, source: source, baseURL: baseURL)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: Coordinator.messageHandlerName
        )
        if webView.navigationDelegate === coordinator {
            webView.navigationDelegate = nil
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        static let messageHandlerName = "imagenDocument"

        var replaceSource: (String) -> Void
        private var loadedBaseURL: URL?
        private var isLoadingShell = false
        private var hasLoadedShell = false
        private var lastAcceptedSource: String?
        private var lastCompletedRevision = 0
        private var lastPostedRevision = 0
        private var pendingUpdate: PendingUpdate?
        private var inFlightUpdates: [Int: String] = [:]
        private let diagramActions = DiagramSVGActionController()

        init(replaceSource: @escaping (String) -> Void) {
            self.replaceSource = replaceSource
        }

        func update(_ webView: WKWebView, source: String, baseURL: URL) {
            if loadedBaseURL != baseURL {
                loadedBaseURL = baseURL
                isLoadingShell = false
                hasLoadedShell = false
                lastAcceptedSource = nil
                pendingUpdate = nil
                inFlightUpdates.removeAll()
            }

            guard lastAcceptedSource != source,
                  pendingUpdate?.source != source,
                  !inFlightUpdates.values.contains(source)
            else {
                return
            }

            lastPostedRevision += 1
            let update = PendingUpdate(revision: lastPostedRevision, source: source)
            pendingUpdate = update

            if hasLoadedShell {
                postPendingUpdate(to: webView)
            } else if !isLoadingShell {
                loadShell(in: webView, baseURL: baseURL)
            }
        }

        func webView(
            _: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            guard navigationAction.navigationType == .linkActivated,
                  let url = navigationAction.request.url
            else {
                decisionHandler(.allow)
                return
            }
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
        }

        func webView(_ webView: WKWebView, didFinish _: WKNavigation!) {
            isLoadingShell = false
            hasLoadedShell = true
            postPendingUpdate(to: webView)
        }

        func webView(_ webView: WKWebView, didFail _: WKNavigation!, withError error: Error) {
            isLoadingShell = false
            hasLoadedShell = false
            webView.loadHTMLString(MarkdownDocumentPreview.failureHTML(error.localizedDescription), baseURL: nil)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation _: WKNavigation!,
            withError error: Error
        ) {
            isLoadingShell = false
            hasLoadedShell = false
            webView.loadHTMLString(MarkdownDocumentPreview.failureHTML(error.localizedDescription), baseURL: nil)
        }

        func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == Self.messageHandlerName,
                  let body = message.body as? [String: Any],
                  let kind = body["kind"] as? String
            else {
                return
            }
            switch kind {
            case "sourceChanged":
                guard let source = body["source"] as? String else { return }
                lastAcceptedSource = source
                replaceSource(source)
            case "diagramMenu":
                guard let webView = message.webView,
                      let blockIndex = body["blockIndex"] as? Int,
                      let locationX = body["x"] as? NSNumber,
                      let locationY = body["y"] as? NSNumber
                else { return }
                diagramActions.presentMenu(
                    in: webView,
                    blockIndex: blockIndex,
                    location: NSPoint(x: locationX.doubleValue, y: locationY.doubleValue)
                )
            case "updateComplete", "updateFailed":
                receiveUpdateResult(body, succeeded: kind == "updateComplete")
            default:
                break
            }
        }

        private func loadShell(in webView: WKWebView, baseURL: URL) {
            do {
                isLoadingShell = true
                let shell = try MarkdownDocumentHTML.shell()
                webView.loadHTMLString(shell, baseURL: baseURL)
            } catch {
                isLoadingShell = false
                webView.loadHTMLString(MarkdownDocumentPreview.failureHTML(error.localizedDescription), baseURL: nil)
            }
        }

        private func postPendingUpdate(to webView: WKWebView) {
            guard hasLoadedShell, let update = pendingUpdate else { return }
            do {
                let data = try JSONSerialization.data(withJSONObject: [
                    "version": 1,
                    "revision": update.revision,
                    "source": update.source,
                ])
                guard let payload = String(data: data, encoding: .utf8) else {
                    throw CocoaError(.formatting)
                }
                let script = """
                (() => {
                  const bridge = window.ImagenDocumentBridge;
                  if (!bridge || typeof bridge.update !== 'function') {
                    throw new Error('ImagenDocumentBridge.update is unavailable');
                  }
                  bridge.update(\(payload)).then(result => {
                    window.webkit.messageHandlers.imagenDocument.postMessage({
                      kind: 'updateComplete',
                      revision: \(update.revision),
                      status: result.status
                    });
                  }).catch(error => {
                    window.webkit.messageHandlers.imagenDocument.postMessage({
                      kind: 'updateFailed',
                      revision: \(update.revision),
                      error: String(error)
                    });
                  });
                })();
                """
                pendingUpdate = nil
                inFlightUpdates[update.revision] = update.source
                webView.evaluateJavaScript(script) { [weak self] _, error in
                    guard let self else { return }
                    if error != nil {
                        inFlightUpdates.removeValue(forKey: update.revision)
                    }
                    if error != nil, pendingUpdate == nil {
                        pendingUpdate = update
                    }
                }
            } catch {
                pendingUpdate = update
            }
        }

        private func receiveUpdateResult(_ body: [String: Any], succeeded: Bool) {
            guard let revision = body["revision"] as? Int,
                  let source = inFlightUpdates.removeValue(forKey: revision),
                  revision >= lastCompletedRevision
            else {
                return
            }
            lastCompletedRevision = revision
            if succeeded, body["status"] as? String == "committed" {
                lastAcceptedSource = source
            } else if !succeeded {
                // The bridge keeps the prior document visible and presents an
                // actionable error. Treat that source as handled until edited.
                lastAcceptedSource = source
            }
        }
    }

    private static func failureHTML(_ message: String) -> String {
        let escaped = message
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return "<body style='font:14px -apple-system;padding:72px'>\(escaped)</body>"
    }
}

private struct PendingUpdate {
    let revision: Int
    let source: String
}
