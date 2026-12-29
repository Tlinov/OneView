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
        preferences.allowsContentJavaScript = scriptPolicy.allowsJavaScript && !source.canReuseWebView
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel, preferences)
            return
        }

        let isMainFrame = navigationAction.targetFrame?.isMainFrame == true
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

    func waitForNavigation(
        _ navigation: WKNavigation,
        deadline: PresentationReadinessDeadline
    ) async throws {
        let receipt = frameProbe.navigationReceipt(for: navigation)
        navigationReceipt = receipt
        webEnvironment.navigationStarted(in: webView, scriptPolicy: scriptPolicy)
        defer {
            if navigationReceipt === receipt { navigationReceipt = nil }
        }
        try await withTaskCancellationHandler {
            try await frameProbe.waitForNavigation(receipt, timeout: deadline.remaining())
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.webView.stopLoading()
            }
        }
        webEnvironment.navigationFinished(in: webView, scriptPolicy: scriptPolicy)
    }
}

package extension SVGPresentationController {
    /// Sets the one canvas/page-scale pair before WebKit starts loading. The
    /// same pair is reused when SwiftUI accepts the prepared surface, so the
    /// first remote layer tree already has the shape the window will reveal.
    @discardableResult
    func stageInitialViewport(_ viewport: CGSize, backingScale: CGFloat) -> CGSize {
        guard !isPrepared, !isInvalidated,
              viewport.width > 0, viewport.height > 0
        else { return canvasView.bounds.size }
        let sourceSize = source.sourceGeometry.naturalPointSize(backingScale: backingScale)
        let magnification = ImageDisplayGeometry.coveringMagnification(imageSize: sourceSize, viewport: viewport)
        canvasView.frame.size = CGSize(
            width: sourceSize.width * magnification,
            height: sourceSize.height * magnification
        )
        canvasView.layoutSubtreeIfNeeded()
        canvasView.imageCanvasSetMagnification(magnification, centeredAt: .zero)
        return canvasView.bounds.size
    }
}
