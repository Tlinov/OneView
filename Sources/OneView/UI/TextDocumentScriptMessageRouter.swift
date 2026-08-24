@preconcurrency import WebKit

/// Routes messages from one retained WebKit configuration to the coordinator
/// that owns the exact sending view. The router owns transport lookup only;
/// each coordinator continues to own its Bridge v6 transaction state.
@MainActor
final class TextDocumentScriptMessageRouter: NSObject, WKScriptMessageHandler {
    private final class WeakCoordinator {
        weak var value: TextDocumentBridgeCoordinator?

        init(_ value: TextDocumentBridgeCoordinator) {
            self.value = value
        }
    }

    private var coordinators: [ObjectIdentifier: WeakCoordinator] = [:]

    func register(_ coordinator: TextDocumentBridgeCoordinator, for webView: WKWebView) {
        coordinators[ObjectIdentifier(webView)] = WeakCoordinator(coordinator)
    }

    func unregister(_ webView: WKWebView) {
        coordinators[ObjectIdentifier(webView)] = nil
    }

    func containsRoute(for webView: WKWebView) -> Bool {
        coordinators[ObjectIdentifier(webView)]?.value != nil
    }

    func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let webView = message.webView,
              let coordinator = coordinators[ObjectIdentifier(webView)]?.value
        else { return }
        coordinator.receiveScriptMessage(message)
    }
}
