import AppKit
@preconcurrency import WebKit

struct WebKitViewportFrameReceipt: Equatable {
    let width: CGFloat
    let height: CGFloat
    let scale: CGFloat
    let rootWidth: CGFloat
    let rootHeight: CGFloat

    var viewportSize: CGSize {
        CGSize(width: width, height: height)
    }

    var rootSize: CGSize {
        CGSize(width: rootWidth, height: rootHeight)
    }

    /// Read both sizes in the same JavaScript turn as the paint observation.
    static let captureScript = """
    (() => {
      const viewport = window.visualViewport;
      const root = getComputedStyle(document.documentElement);
      return {
        width: viewport?.width ?? window.innerWidth,
        height: viewport?.height ?? window.innerHeight,
        scale: viewport?.scale ?? 1,
        rootWidth: parseFloat(root.width),
        rootHeight: parseFloat(root.height)
      };
    })()
    """

    init?(_ value: Any?) {
        guard let payload = value as? [String: Any],
              let width = payload["width"] as? NSNumber,
              let height = payload["height"] as? NSNumber,
              let scale = payload["scale"] as? NSNumber,
              let rootWidth = payload["rootWidth"] as? NSNumber,
              let rootHeight = payload["rootHeight"] as? NSNumber
        else { return nil }
        self.width = CGFloat(width.doubleValue)
        self.height = CGFloat(height.doubleValue)
        self.scale = CGFloat(scale.doubleValue)
        self.rootWidth = CGFloat(rootWidth.doubleValue)
        self.rootHeight = CGFloat(rootHeight.doubleValue)
    }
}

struct WebKitTextDocumentFrameReceipt: Equatable {
    let visibleDocumentID: String
    let visibleGeneration: Int
}

@MainActor
extension WebKitFrameProbe {
    /// A window can stop receiving display callbacks while a document loads.
    static let suspendedDisplayFallbackMilliseconds = 50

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

    /// On a pinch WebKit can publish the new scale before the new width.
    /// Use the post-update snapshot as the barrier before sampling either.
    func confirmedViewport(
        in webView: WKWebView, rect: CGRect, deadline: PresentationReadinessDeadline,
        didPaint: @escaping (NSImage) -> Void
    ) async throws -> WebKitViewportFrameReceipt {
        try await confirmCompositorFrame(
            in: webView, rect: rect, timeout: deadline.remaining(), didPaint: didPaint
        )
        try Task.checkCancellation()
        let value = try await callAsyncJavaScript(
            "return \(WebKitViewportFrameReceipt.captureScript);", in: webView, timeout: deadline.remaining()
        )
        guard let receipt = WebKitViewportFrameReceipt(value) else {
            throw PresentationPreparationError.renderingFailed
        }
        return receipt
    }

    private func frameReceipt(
        _ read: String, in webView: WKWebView, timeout: Duration, readsHiddenIdentity: Bool = false
    ) async throws -> Any? {
        try await callAsyncJavaScript(
            """
            const read = () => { \(read) };
            \(readsHiddenIdentity ? "if (document.hidden) return read();" : "")
            await new Promise(resolve => {
              const capture = () => { clearTimeout(fallback); resolve(); };
              const frameRequest = requestAnimationFrame(capture);
              const fallback = setTimeout(() => {
                cancelAnimationFrame(frameRequest);
                resolve();
              }, \(Self.suspendedDisplayFallbackMilliseconds));
            });
            return read();
            """,
            in: webView, timeout: timeout
        )
    }

    func animationFrameTextDocumentReceipt(
        in webView: WKWebView,
        timeout: Duration
    ) async throws -> WebKitTextDocumentFrameReceipt {
        let value = try await frameReceipt(
            """
            const bridge = window.OneViewDocumentBridge;
            if (!bridge || typeof bridge.inspect !== 'function') {
              throw Object.assign(new Error('Text bridge unavailable'), { code: 'bridge_unavailable' });
            }
            const state = bridge.inspect();
            return {
              visibleDocumentID: state.visibleDocumentID || '',
              visibleGeneration: state.visibleGeneration || 0
            };
            """,
            in: webView, timeout: timeout, readsHiddenIdentity: true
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
        let value = try await frameReceipt(
            "return \(WebKitViewportFrameReceipt.captureScript);", in: webView, timeout: timeout
        )
        guard let receipt = WebKitViewportFrameReceipt(value) else {
            throw PresentationPreparationError.renderingFailed
        }
        return receipt
    }
}
