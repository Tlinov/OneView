import AppKit
import WebKit

/// Owns the complete rendered-Markdown viewport: its stable logical page,
/// real WebKit magnification, gesture anchor, and window/detail transition.
@MainActor
final class TextDocumentViewportController {
    private let input: TextZoomInputController
    private let viewportState = TextDocumentViewportState()

    var isApplyingZoom: Bool {
        viewportState.isApplyingZoom
    }

    init(lastCommandID: UUID? = nil) {
        input = TextZoomInputController(lastCommandID: lastCommandID)
    }

    func reset(in webView: WKWebView) {
        input.reset()
        viewportState.reset()
        if abs(webView.magnification - 1) > 0.000_001 {
            webView.setMagnification(1, centeredAt: viewportCenter(in: webView))
        }
        prepareDocumentLayout(in: webView)
    }

    func prepareDocumentLayout(in webView: WKWebView) {
        viewportState.prepare(
            viewportWidth: webView.bounds.width,
            magnification: webView.magnification
        )
        applyDocumentLayout(in: webView)
    }

    func rebaseDocumentLayoutAfterExternalResize(in webView: WKWebView) {
        viewportState.rebaseAfterExternalResize(
            viewportWidth: webView.bounds.width,
            magnification: webView.magnification
        )
        applyDocumentLayout(in: webView)
    }

    private func applyDocumentLayout(in webView: WKWebView) {
        guard let logicalPageWidth = viewportState.logicalPageWidth else { return }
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
        guard let command = input.command(for: command) else { return }
        switch command {
        case .fit, .actualSize:
            setMagnification(1, viewportAnchorY: 0.5, in: webView, scaleWindow: scaleWindow)
        case .zoomIn, .zoomOut:
            guard let factor = command.zoomFactor else { return }
            zoom(
                by: factor,
                viewportAnchor: CGPoint(x: 0.5, y: 0.5),
                in: webView,
                scaleWindow: scaleWindow
            )
        }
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
        prepareDocumentLayout(in: webView)
        viewportState.applyZoom(
            currentMagnification: webView.magnification,
            factor: factor,
            scaleWindow: scaleWindow
        ) { resolved in
            apply(
                resolved,
                viewportAnchorY: viewportAnchor.y,
                in: webView
            )
        }
    }

    private func setMagnification(
        _ magnification: CGFloat,
        viewportAnchorY: CGFloat,
        in webView: WKWebView,
        scaleWindow: TextDocumentWindowScaleHandler
    ) {
        prepareDocumentLayout(in: webView)
        viewportState.applyMagnification(
            currentMagnification: webView.magnification,
            requestedMagnification: magnification,
            scaleWindow: scaleWindow
        ) { resolved in
            apply(resolved, viewportAnchorY: viewportAnchorY, in: webView)
        }
    }

    private func apply(
        _ magnification: CGFloat,
        viewportAnchorY: CGFloat,
        in webView: WKWebView
    ) {
        webView.window?.contentView?.layoutSubtreeIfNeeded()
        // A fixed-width reading page may follow the gesture vertically, but a
        // horizontal gesture anchor can push the whole column off screen.
        let center = CGPoint(
            x: webView.bounds.midX,
            y: webView.bounds.minY + webView.bounds.height * min(max(viewportAnchorY, 0), 1)
        )
        webView.setMagnification(magnification, centeredAt: center)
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
