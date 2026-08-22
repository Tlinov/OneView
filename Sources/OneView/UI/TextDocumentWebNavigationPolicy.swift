import WebKit

enum TextDocumentWebNavigationDecision {
    case allow
    case cancel
    case activateReference
}

enum TextDocumentWebNavigationPolicy {
    @MainActor
    static func decision(
        for action: WKNavigationAction,
        isLoadingShell: Bool,
        isLoadingFailurePage: Bool
    ) -> TextDocumentWebNavigationDecision {
        let url = action.request.url
        let scheme = url?.scheme?.lowercased()
        let isMainFrame = action.targetFrame?.isMainFrame != false
        let isRendererAsset = scheme == DocumentRendererAssetSchemeHandler.scheme
        let isBlank = scheme == "about"
        let isShellFragment = action.navigationType == .linkActivated
            && isMainFrame
            && isRendererAsset
            && url?.host == "shell"
            && url?.path == "/"
            && url?.fragment?.isEmpty == false

        if isShellFragment {
            return .allow
        }
        let allowsShellLoad = isMainFrame && isLoadingShell && (isBlank || isRendererAsset)
        if allowsShellLoad {
            return .allow
        }
        if isMainFrame, isLoadingFailurePage, isBlank {
            return .allow
        }
        if isRendererAsset {
            return isMainFrame ? .cancel : .allow
        }
        return .activateReference
    }
}
