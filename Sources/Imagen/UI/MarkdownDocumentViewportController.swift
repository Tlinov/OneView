import AppKit
import WebKit

/// Owns the complete rendered-Markdown viewport: its stable logical page,
/// real WebKit magnification, gesture anchor, and window/detail transition.
@MainActor
final class MarkdownDocumentViewportController {
    private static let maximumMagnification: CGFloat = 16
    private let input = TextZoomInputController()
    private var logicalPageWidth: CGFloat?
    private(set) var isApplyingZoom = false

    func reset(in webView: WKWebView) {
        input.reset()
        logicalPageWidth = nil
        if abs(webView.magnification - 1) > 0.000_001 {
            webView.setMagnification(1, centeredAt: viewportCenter(in: webView))
        }
        prepareDocumentLayout(in: webView)
    }

    func prepareDocumentLayout(in webView: WKWebView) {
        if logicalPageWidth == nil, webView.bounds.width >= 100 {
            logicalPageWidth = webView.bounds.width / max(webView.magnification, 0.01)
        }
        applyDocumentLayout(in: webView)
    }

    func rebaseDocumentLayoutAfterExternalResize(in webView: WKWebView) {
        guard !isApplyingZoom, abs(webView.magnification - 1) < 0.001,
              webView.bounds.width >= 100
        else { return }
        logicalPageWidth = webView.bounds.width
        applyDocumentLayout(in: webView)
    }

    private func applyDocumentLayout(in webView: WKWebView) {
        guard let logicalPageWidth else { return }
        let width = String(
            format: "%.6f",
            locale: Locale(identifier: "en_US_POSIX"),
            logicalPageWidth
        )
        webView.evaluateJavaScript(
            """
            (() => {
              const root = document.documentElement;
              root.style.setProperty('--imagen-page-width','\(width)px');
              root.classList.toggle('imagen-compact-page', \(logicalPageWidth <= 620));
            })()
            """
        )
    }

    func consume(
        _ command: ViewerControls.Event?,
        in webView: WKWebView,
        scaleWindow: TextDocumentWindowScaleHandler
    ) {
        guard let factor = input.factor(for: command) else { return }
        zoom(
            by: factor,
            viewportAnchor: CGPoint(x: 0.5, y: 0.5),
            in: webView,
            scaleWindow: scaleWindow
        )
    }

    func magnify(
        with event: NSEvent,
        in webView: WKWebView,
        scaleWindow: TextDocumentWindowScaleHandler
    ) {
        let localPoint = event.window == nil
            ? CGPoint(x: webView.bounds.midX, y: webView.bounds.midY)
            : webView.convert(event.locationInWindow, from: nil)
        let anchor = normalized(localPoint, in: webView.bounds)
        guard let step = input.step(
            phase: event.phase,
            magnification: event.magnification,
            viewportAnchor: anchor
        ) else { return }
        zoom(
            by: step.factor,
            viewportAnchor: step.viewportAnchor,
            in: webView,
            scaleWindow: scaleWindow
        )
    }

    func zoom(
        by factor: CGFloat,
        viewportAnchor: CGPoint = CGPoint(x: 0.5, y: 0.5),
        in webView: WKWebView,
        scaleWindow: TextDocumentWindowScaleHandler
    ) {
        guard factor.isFinite, factor > 0, factor != 1 else { return }
        prepareDocumentLayout(in: webView)
        let requested = min(webView.magnification * factor, Self.maximumMagnification)
        isApplyingZoom = true
        let resolved = scaleWindow(requested)?.documentMagnification ?? max(1, requested)
        defer { isApplyingZoom = false }
        guard abs(resolved - webView.magnification) > 0.000_001 else { return }

        webView.window?.contentView?.layoutSubtreeIfNeeded()
        let center = CGPoint(
            x: webView.bounds.minX + webView.bounds.width * min(max(viewportAnchor.x, 0), 1),
            y: webView.bounds.minY + webView.bounds.height * min(max(viewportAnchor.y, 0), 1)
        )
        webView.setMagnification(resolved, centeredAt: center)
    }

    private func normalized(_ point: CGPoint, in bounds: CGRect) -> CGPoint {
        guard bounds.width > 0, bounds.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(
            x: (point.x - bounds.minX) / bounds.width,
            y: (point.y - bounds.minY) / bounds.height
        )
    }

    private func viewportCenter(in webView: WKWebView) -> CGPoint {
        CGPoint(x: webView.bounds.midX, y: webView.bounds.midY)
    }
}
