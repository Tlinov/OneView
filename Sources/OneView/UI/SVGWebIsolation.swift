@preconcurrency import WebKit

/// Owns the one cached content rule that denies SVG network traffic before
/// navigation starts.
@MainActor
enum SVGWebIsolation {
    private static var cachedRule: WKContentRuleList?

    static func networkBlockRule(
        frameProbe: WebKitFrameProbe,
        deadline: PresentationReadinessDeadline
    ) async throws -> WKContentRuleList {
        if let cachedRule {
            try deadline.check()
            return cachedRule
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
        return rule
    }
}
