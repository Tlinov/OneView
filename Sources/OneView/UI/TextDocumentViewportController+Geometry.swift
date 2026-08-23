import AppKit
import WebKit

extension TextDocumentViewportController {
    func projectedNativeViewportSize(
        for plan: TextDocumentWindowScalePlan?,
        in webView: TextDocumentWebView
    ) -> CGSize {
        let currentSize = nativeViewportSize(in: webView)
        guard let plan, let window = webView.window else { return currentSize }
        let sourceContentSize = window.contentRect(forFrameRect: plan.sourceFrame).size
        return CGSize(
            width: max(1, currentSize.width + plan.contentSize.width - sourceContentSize.width),
            height: max(1, currentSize.height + plan.contentSize.height - sourceContentSize.height)
        )
    }

    func projectedWebViewFrameSize(
        for plan: TextDocumentWindowScalePlan?,
        in webView: TextDocumentWebView
    ) -> CGSize? {
        guard let plan, plan.targetFrame != plan.sourceFrame,
              let window = webView.window
        else { return nil }
        let sourceContentSize = window.contentRect(forFrameRect: plan.sourceFrame).size
        return CGSize(
            width: max(1, webView.bounds.width + plan.contentSize.width - sourceContentSize.width),
            height: max(1, webView.bounds.height + plan.contentSize.height - sourceContentSize.height)
        )
    }

    func achievedNativeViewportSize(
        _ projectedViewportSize: CGSize,
        for plan: TextDocumentWindowScalePlan?,
        committedScale: TextDocumentWindowScale?
    ) -> CGSize {
        guard let plan, let committedScale else { return projectedViewportSize }
        return CGSize(
            width: max(
                1,
                projectedViewportSize.width
                    + committedScale.contentSize.width - plan.contentSize.width
            ),
            height: max(
                1,
                projectedViewportSize.height
                    + committedScale.contentSize.height - plan.contentSize.height
            )
        )
    }

    func achievedWebViewFrameSize(
        _ projectedFrameSize: CGSize?,
        for plan: TextDocumentWindowScalePlan?,
        committedScale: TextDocumentWindowScale?
    ) -> CGSize? {
        guard let projectedFrameSize, let plan, let committedScale else { return nil }
        return CGSize(
            width: max(
                1,
                projectedFrameSize.width
                    + committedScale.contentSize.width - plan.contentSize.width
            ),
            height: max(
                1,
                projectedFrameSize.height
                    + committedScale.contentSize.height - plan.contentSize.height
            )
        )
    }

    func achievedLogicalViewport(
        _ projectedViewportSize: CGSize,
        for plan: TextDocumentWindowScalePlan?,
        committedScale: TextDocumentWindowScale?,
        magnification: CGFloat
    ) -> CGSize {
        let viewport = achievedNativeViewportSize(
            projectedViewportSize,
            for: plan,
            committedScale: committedScale
        )
        return CGSize(
            width: viewport.width / max(magnification, 0.01),
            height: viewport.height / max(magnification, 0.01)
        )
    }

    func viewportMatches(
        _ viewport: TextDocumentViewportSnapshot,
        expected: CGSize
    ) -> Bool {
        sizesMatch(viewport.editorViewportSize, expected)
    }

    private func nativeViewportSize(in webView: TextDocumentWebView) -> CGSize {
        let insets = webView.safeAreaInsets
        return CGSize(
            width: max(1, webView.bounds.width - insets.left - insets.right),
            height: max(1, webView.bounds.height - insets.top - insets.bottom)
        )
    }

    func sizesMatch(_ lhs: CGSize, _ rhs: CGSize) -> Bool {
        abs(lhs.width - rhs.width) <= 1
            && abs(lhs.height - rhs.height) <= 1
    }
}
