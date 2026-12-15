import AppKit
@preconcurrency import WebKit

struct WebKitViewportFrameReceipt {
    let width: CGFloat
    let height: CGFloat
    let rootWidth: CGFloat
    let rootHeight: CGFloat
}

struct WebKitTextDocumentFrameReceipt: Equatable {
    let visibleDocumentID: String
    let visibleGeneration: Int
}

@MainActor
extension WebKitFrameProbe {
    /// The image only confirms that WebKit painted the requested region.
    /// Keep its aspect ratio and at least one point on the short edge when downscaling.
    func confirmCompositorFrame(
        in webView: WKWebView, rect: CGRect, timeout: Duration,
        didPaint: ((NSImage) -> Void)? = nil
    ) async throws {
        guard !rect.isEmpty, !rect.isInfinite else { throw PresentationPreparationError.renderingFailed }
        let longestEdge = max(rect.width, rect.height)
        let shortestEdge = min(rect.width, rect.height)
        let maximumEdge: CGFloat = 320
        let scale = min(1, max(maximumEdge / longestEdge, 1 / shortestEdge))

        let configuration = WKSnapshotConfiguration()
        configuration.rect = rect
        configuration.snapshotWidth = NSNumber(value: Double(rect.width * scale))
        configuration.afterScreenUpdates = true
        let image = try await snapshot(of: webView, configuration: configuration, timeout: timeout)
        didPaint?(image)
    }

    func animationFrameTextDocumentReceipt(
        in webView: WKWebView,
        timeout: Duration
    ) async throws -> WebKitTextDocumentFrameReceipt {
        // A hidden pending WebView can pause its display link. The short timer
        // keeps the identity receipt live; the paired snapshot remains the
        // compositor proof for the same document and generation.
        let value = try await callAsyncJavaScript(
            """
            return await new Promise((resolve, reject) => {
              let finished = false;
              const capture = () => {
                if (finished) return;
                finished = true;
                const bridge = window.OneViewDocumentBridge;
                if (!bridge || typeof bridge.inspect !== 'function') {
                  reject(Object.assign(new Error('Text bridge unavailable'), {
                    code: 'bridge_unavailable'
                  }));
                  return;
                }
                const state = bridge.inspect();
                resolve({
                  visibleDocumentID: state.visibleDocumentID || '',
                  visibleGeneration: state.visibleGeneration || 0
                });
              };
              const frameRequest = requestAnimationFrame(capture);
              setTimeout(() => {
                cancelAnimationFrame(frameRequest);
                capture();
              }, 50);
            });
            """,
            in: webView,
            timeout: timeout
        )
        guard let payload = value as? [String: Any],
              let visibleDocumentID = payload["visibleDocumentID"] as? String,
              let generation = payload["visibleGeneration"] as? NSNumber
        else { throw PresentationPreparationError.renderingFailed }
        return WebKitTextDocumentFrameReceipt(
            visibleDocumentID: visibleDocumentID,
            visibleGeneration: generation.intValue
        )
    }

    func animationFrameViewportReceipt(
        in webView: WKWebView,
        timeout: Duration
    ) async throws -> WebKitViewportFrameReceipt {
        // WebKit may suspend rAF for an occluded pending surface. The one timer
        // boundary keeps that receipt live; the paired snapshot remains the
        // proof that the compositor actually produced the requested frame.
        let value = try await callAsyncJavaScript(
            """
            return await new Promise(resolve => {
              let finished = false;
              const capture = () => {
                if (finished) return;
                finished = true;
                const viewport = window.visualViewport;
                const root = getComputedStyle(document.documentElement);
                resolve({
                  width: viewport?.width ?? window.innerWidth,
                  height: viewport?.height ?? window.innerHeight,
                  rootWidth: parseFloat(root.width),
                  rootHeight: parseFloat(root.height)
                });
              };
              const frameRequest = requestAnimationFrame(capture);
              setTimeout(() => {
                cancelAnimationFrame(frameRequest);
                capture();
              }, 50);
            });
            """,
            in: webView,
            timeout: timeout
        )
        guard let payload = value as? [String: Any],
              let width = payload["width"] as? NSNumber,
              let height = payload["height"] as? NSNumber,
              let rootWidth = payload["rootWidth"] as? NSNumber,
              let rootHeight = payload["rootHeight"] as? NSNumber
        else { throw PresentationPreparationError.renderingFailed }
        return WebKitViewportFrameReceipt(
            width: CGFloat(width.doubleValue),
            height: CGFloat(height.doubleValue),
            rootWidth: CGFloat(rootWidth.doubleValue),
            rootHeight: CGFloat(rootHeight.doubleValue)
        )
    }
}
