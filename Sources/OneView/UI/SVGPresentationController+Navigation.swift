import Foundation
@preconcurrency import WebKit

extension SVGPresentationController: WKNavigationDelegate {
    package func webView(
        _: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping @MainActor (
            WKNavigationActionPolicy,
            WKWebpagePreferences
        ) -> Void
    ) {
        preferences.allowsContentJavaScript = scriptPolicy.allowsJavaScript
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel, preferences)
            return
        }

        let isMainFrame = navigationAction.targetFrame?.isMainFrame != false
        let allowed = isMainFrame && resourceHandler.isSourceDocumentURL(url)
        decisionHandler(allowed ? .allow : .cancel, preferences)
    }

    package func webView(_: WKWebView, didFinish navigation: WKNavigation!) {
        guard let navigation else { return }
        navigationReceipt?.resolveSuccess(for: navigation)
    }

    package func webView(_: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard let navigation else { return }
        navigationReceipt?.resolveFailure(error, for: navigation)
    }

    package func webView(
        _: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        guard let navigation else { return }
        navigationReceipt?.resolveFailure(error, for: navigation)
    }
}
