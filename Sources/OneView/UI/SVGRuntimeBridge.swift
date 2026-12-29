import Foundation
@preconcurrency import WebKit

struct SVGRuntimeState: Equatable {
    /// Cached opening images are admitted only for static, self-contained drawings.
    static let selfContainedDrawing = Self(
        ready: true, hasAnimation: false, hasInteraction: false, paintedViewport: nil
    )

    let ready: Bool
    let hasAnimation: Bool
    let hasInteraction: Bool
    let paintedViewport: WebKitViewportFrameReceipt?
}

/// Owns every JavaScript exchange with the live SVG document. The presentation
/// controller owns lifecycle; this value translates native state into one
/// runtime vocabulary and returns typed receipts.
@MainActor
final class SVGRuntimeBridge {
    private let webView: WKWebView
    private let frameProbe: WebKitFrameProbe
    private let allowsJavaScript: Bool
    private let hasAuthoredScript: Bool
    private let hasDeclarativeAnimation: Bool
    private let hasAuthoredInteraction: Bool
    private let usesOpeningImage: Bool
    private let hasCachedDrawing: Bool

    init(
        webView: WKWebView,
        frameProbe: WebKitFrameProbe,
        scriptPolicy: SVGScriptPolicy,
        source: SVGPreparedSource,
        hasCachedOpeningImage: Bool
    ) {
        self.webView = webView
        usesOpeningImage = source.usesOpeningImage && !hasCachedOpeningImage
        hasCachedDrawing = source.usesOpeningImage && hasCachedOpeningImage
        self.frameProbe = frameProbe
        allowsJavaScript = scriptPolicy.allowsJavaScript
        hasAuthoredScript = source.hasAuthoredScript
        hasDeclarativeAnimation = source.hasDeclarativeAnimation
        hasAuthoredInteraction = source.hasAuthoredInteraction
        let viewportSize = source.sourceGeometry.naturalPointSize(backingScale: 1)
        if usesOpeningImage {
            SVGOpeningImage.install(in: webView, size: viewportSize)
        }
        webView.configuration.userContentController.addUserScript(
            WKUserScript(
                source: Self.viewportStyle(for: viewportSize),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
    }

    func initialState(
        deadline: PresentationReadinessDeadline, restoringAuthoredDrawing: Bool
    ) async throws -> SVGRuntimeState {
        if hasCachedDrawing { return .selfContainedDrawing }
        return try await state(deadline: deadline, restoringAuthoredDrawing: restoringAuthoredDrawing)
    }

    func state(
        deadline: PresentationReadinessDeadline, restoringAuthoredDrawing: Bool = false
    ) async throws -> SVGRuntimeState {
        if restoringAuthoredDrawing { try await restoreAuthoredDrawing(timeout: deadline.remaining()) }
        let inspect = stateScript
        while true {
            let value: Any? = if usesOpeningImage {
                try await frameProbe.callAsyncJavaScript(
                    "await window.__oneviewOpeningImage?.ready;\nreturn \(inspect);",
                    in: webView, timeout: deadline.remaining()
                )
            } else {
                try await frameProbe.evaluateJavaScript(inspect, in: webView, timeout: deadline.remaining())
            }
            try deadline.check()
            guard let payload = value as? [String: Any] else {
                throw PresentationPreparationError.renderingFailed
            }
            let state = SVGRuntimeState(
                ready: payload["ready"] as? Bool ?? false,
                hasAnimation: payload["hasAnimation"] as? Bool ?? false,
                hasInteraction: payload["hasInteraction"] as? Bool ?? false,
                paintedViewport: WebKitViewportFrameReceipt(payload["paintedViewport"])
            )
            if state.ready { return state }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// WebKit resolves percentage limits against the scaled view. Keep the root
    /// at its logical size so page magnification applies the scale only once.
    private static func viewportStyle(for size: CGSize) -> String {
        """
        (() => {
          const svgDocument = document, svgWindow = window;
          if (!svgWindow.__oneviewViewportStyle
              && typeof svgWindow.CSSStyleSheet === 'function'
              && 'adoptedStyleSheets' in svgDocument) {
            const sheet = new svgWindow.CSSStyleSheet();
            sheet.replaceSync(`
              :root {
                width: \(size.width)px !important;
                height: \(size.height)px !important;
                min-width: 0 !important;
                min-height: 0 !important;
                max-width: none !important;
                max-height: none !important;
                overflow: hidden !important;
              }
              ::-webkit-scrollbar { width: 0; height: 0; display: none; }
            `);
            svgDocument.adoptedStyleSheets = [...svgDocument.adoptedStyleSheets, sheet];
            svgWindow.__oneviewViewportStyle = sheet;
          }
        })()
        """
    }

    private var stateScript: String {
        let authoredScript = allowsJavaScript && hasAuthoredScript
        return """
        (() => {
          const svgDocument = document;
          const svgWindow = window;
          const root = svgDocument.documentElement;
          const opening = \(usesOpeningImage ? "svgWindow.__oneviewOpeningImage" : "null");
          if ((opening && !opening.image) || svgDocument.readyState !== 'complete'
              || !root
              || root.localName?.toLowerCase() !== 'svg') {
            return { ready: false, hasAnimation: false, hasInteraction: false };
          }
          const animations = svgDocument.getAnimations ? svgDocument.getAnimations() : [];
          const declarativeAnimation = \(hasDeclarativeAnimation ? "true" : "false");
          const authoredInteraction = \(hasAuthoredInteraction ? "true" : "false");
          const authoredScript = \(authoredScript ? "true" : "false");
          const interactiveStyle = Array.from(svgDocument.styleSheets || []).some(sheet => {
            try {
              const visitsPointerState = rules => Array.from(rules || []).some(rule =>
                String(rule.selectorText || '').includes(':hover')
                || String(rule.selectorText || '').includes(':active')
                || visitsPointerState(rule.cssRules)
              );
              return visitsPointerState(sheet.cssRules);
            } catch (_) {
              return false;
            }
          });
          const hasAnimation = Boolean(declarativeAnimation || animations.length);
          const hasInteraction = Boolean(authoredInteraction || authoredScript || interactiveStyle);
          let paintedViewport = null;
          if (!opening && !hasAnimation && !hasInteraction && svgWindow.__oneviewViewportStyle) {
            const navigation = performance.getEntriesByType('navigation')[0];
            const paint = performance.getEntriesByName('first-contentful-paint', 'paint')[0];
            if (navigation?.loadEventEnd > 0 && paint?.startTime >= navigation.loadEventEnd
                && svgDocument.fonts?.status === 'loaded' && performance.getEntriesByType('resource').length === 0) {
              paintedViewport = \(WebKitViewportFrameReceipt.captureScript);
            }
          }
          return { ready: true, hasAnimation, hasInteraction, paintedViewport };
        })()
        """
    }

    func restoreAuthoredDrawing(timeout: Duration) async throws {
        guard usesOpeningImage else { return }
        _ = try await frameProbe.evaluateJavaScript(
            SVGOpeningImage.restoreAuthoredDrawing, in: webView, timeout: timeout
        )
    }

    func evaluateInDocument(
        _ expression: String, timeout: Duration, drawingChanged: (() -> Void)? = nil
    ) async throws -> Any? {
        try await restoreAuthoredDrawing(timeout: timeout)
        let script = usesOpeningImage || hasCachedDrawing
            ? SVGDrawingPixels.observeChanges(before: expression)
            : expression
        let result = try await frameProbe.evaluateJavaScript(script, in: webView, timeout: timeout)
        if let drawingChanged, try await frameProbe.evaluateJavaScript(
            "Boolean(window.__oneviewDrawingChanged)", in: webView, timeout: timeout
        ) as? Bool == true { drawingChanged() }
        return result
    }

    func synchronizePlayback(
        isPlaying: Bool,
        deadline: PresentationReadinessDeadline
    ) async throws {
        _ = try await frameProbe.evaluateJavaScript(
            playbackScript(isPlaying: isPlaying),
            in: webView,
            timeout: deadline.remaining()
        )
        try deadline.check()
    }

    func synchronizeInitialState(
        hasAnimation: Bool,
        isPlaying: Bool,
        deadline: PresentationReadinessDeadline
    ) async throws {
        if hasAnimation {
            try await synchronizePlayback(isPlaying: isPlaying, deadline: deadline)
        }
    }

    func applyPlayback(isPlaying: Bool) {
        webView.evaluateJavaScript(playbackScript(isPlaying: isPlaying)) { _, _ in }
    }

    private func playbackScript(isPlaying: Bool) -> String {
        """
        (() => {
          const svgDocument = document;
          const root = svgDocument?.documentElement;
          const playing = \(isPlaying ? "true" : "false");
          if (playing) root?.unpauseAnimations?.();
          else root?.pauseAnimations?.();
          for (const animation of (svgDocument?.getAnimations?.() || [])) {
            if (playing) animation.play(); else animation.pause();
          }
        })()
        """
    }
}
