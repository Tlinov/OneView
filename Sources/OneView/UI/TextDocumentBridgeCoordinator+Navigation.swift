import Foundation
@preconcurrency import WebKit

extension TextDocumentBridgeCoordinator: WKNavigationDelegate {
    func webView(
        _: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        switch TextDocumentWebNavigationPolicy.decision(
            for: navigationAction,
            isLoadingShell: isLoadingShell
        ) {
        case .allow:
            decisionHandler(.allow)
        case .activateReference:
            referenceNavigator.activate(navigationAction, documentRoot: loadedBaseURL)
            decisionHandler(.cancel)
        case .cancel:
            decisionHandler(.cancel)
        }
    }

    func webView(_: WKWebView, didFinish navigation: WKNavigation!) {
        if let shellNavigation, navigation === shellNavigation {
            self.shellNavigation = nil
        }
    }

    func webView(_: WKWebView, didFail navigation: WKNavigation!, withError _: Error) {
        failNavigation(navigation)
    }

    func webView(
        _: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError _: Error
    ) {
        failNavigation(navigation)
    }

    func webViewWebContentProcessDidTerminate(_: WKWebView) {
        finishRuntimeFailure(TextDocumentBridgeError.failed(code: "web_process_terminated"))
    }
}
