@preconcurrency import WebKit

/// A local navigation requires the compiled network block rule.
@MainActor
struct SVGWebIsolation {
    private static var cachedRule: WKContentRuleList?
    private let rule: WKContentRuleList

    /// Only a generated oneview-svg origin can be navigated in this view.
    /// Checking the reputation of its random host can start a network lookup
    /// and stall WebKit's response policy even after the local bytes arrive.
    func loadDocument(
        _ presentation: SVGPresentationController,
        waitForNavigation: (WKNavigation) async throws -> Void
    ) async throws {
        let webView = presentation.canvasView.renderingView
        guard webView.navigationDelegate === presentation else {
            throw PresentationPreparationError.renderingFailed
        }
        let configuration = webView.configuration
        configuration.userContentController.removeAllContentRuleLists()
        configuration.userContentController.add(rule)
        let preferences = configuration.preferences
        let previous = preferences.isFraudulentWebsiteWarningEnabled
        preferences.isFraudulentWebsiteWarningEnabled = false
        defer { preferences.isFraudulentWebsiteWarningEnabled = previous }

        let url = presentation.resourceHandler.sourceURL
        // Data navigations have no back/forward entry. Preserve the exact bytes
        // and unique origin. Other documents keep the streaming scheme handler.
        let navigation: WKNavigation? = if presentation.source.canReuseWebView {
            webView.load(
                presentation.source.sourceData, mimeType: "image/svg+xml",
                characterEncodingName: "UTF-8", baseURL: url
            )
        } else {
            webView.load(URLRequest(url: url))
        }
        guard let navigation else {
            throw PresentationPreparationError.renderingFailed
        }
        try await waitForNavigation(navigation)
    }

    static func prepare(
        frameProbe: WebKitFrameProbe,
        deadline: PresentationReadinessDeadline
    ) async throws -> Self {
        if let cachedRule {
            try deadline.check()
            return Self(rule: cachedRule)
        }
        let source = """
        [
          { "trigger": { "url-filter": "^http" }, "action": { "type": "block" } },
          { "trigger": { "url-filter": "^ws" }, "action": { "type": "block" } },
          { "trigger": { "url-filter": "^ftp" }, "action": { "type": "block" } }
        ]
        """
        let rule = try await frameProbe.compileContentRuleList(
            identifier: "com.oneview.viewer.svg-network-isolation-v1",
            source: source,
            timeout: deadline.remaining()
        )
        try deadline.check()
        cachedRule = rule
        return Self(rule: rule)
    }
}
