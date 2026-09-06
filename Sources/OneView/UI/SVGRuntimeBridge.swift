import Foundation
@preconcurrency import WebKit

struct SVGRuntimeState: Equatable {
    let ready: Bool
    let hasAnimation: Bool
    let hasInteraction: Bool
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

    init(
        webView: WKWebView,
        frameProbe: WebKitFrameProbe,
        scriptPolicy: SVGScriptPolicy,
        source: SVGPreparedSource
    ) {
        self.webView = webView
        self.frameProbe = frameProbe
        allowsJavaScript = scriptPolicy.allowsJavaScript
        hasAuthoredScript = source.hasAuthoredScript
    }

    func state(deadline: PresentationReadinessDeadline) async throws -> SVGRuntimeState {
        while true {
            let value = try await frameProbe.evaluateJavaScript(
                stateScript,
                in: webView,
                timeout: deadline.remaining()
            )
            try deadline.check()
            guard let payload = value as? [String: Any] else {
                throw PresentationPreparationError.renderingFailed
            }
            let state = SVGRuntimeState(
                ready: payload["ready"] as? Bool ?? false,
                hasAnimation: payload["hasAnimation"] as? Bool ?? false,
                hasInteraction: payload["hasInteraction"] as? Bool ?? false
            )
            if state.ready { return state }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private var stateScript: String {
        let authoredScript = allowsJavaScript && hasAuthoredScript
        return """
        (() => {
          const host = document.getElementById('oneview-svg-document');
          const svgDocument = host?.contentDocument;
          const svgWindow = host?.contentWindow;
          const root = svgDocument?.documentElement;
          if (!svgWindow
              || svgDocument.readyState !== 'complete'
              || !root
              || root.localName?.toLowerCase() !== 'svg') {
            return { ready: false, hasAnimation: false, hasInteraction: false };
          }
          if (!svgWindow.__oneviewViewportStyle
              && typeof svgWindow.CSSStyleSheet === 'function'
              && 'adoptedStyleSheets' in svgDocument) {
            const sheet = new svgWindow.CSSStyleSheet();
            sheet.replaceSync(`
              :root {
                width: 100% !important;
                height: 100% !important;
                overflow: hidden !important;
              }
              ::-webkit-scrollbar { width: 0; height: 0; display: none; }
            `);
            svgDocument.adoptedStyleSheets = [...svgDocument.adoptedStyleSheets, sheet];
            svgWindow.__oneviewViewportStyle = sheet;
          }
          const smil = svgDocument.querySelector('animate, animateMotion, animateTransform, set');
          const animations = svgDocument.getAnimations ? svgDocument.getAnimations() : [];
          const authoredLink = svgDocument.querySelector('[tabindex], foreignObject')
            || Array.from(svgDocument.querySelectorAll('a')).some(link =>
              link.hasAttribute('href')
              || link.hasAttributeNS('http://www.w3.org/1999/xlink', 'href')
            );
          const authoredScript = \(authoredScript ? "true" : "false");
          const authoredHandler = \(allowsJavaScript ? "true" : "false")
            && Array.from(svgDocument.querySelectorAll('*')).some(element =>
              Array.from(element.attributes || []).some(attribute =>
                attribute.name.toLowerCase().startsWith('on')
              )
            );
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
          return {
            ready: true,
            hasAnimation: Boolean(smil || animations.length),
            hasInteraction: Boolean(
              authoredLink || authoredScript || authoredHandler || interactiveStyle
            )
          };
        })()
        """
    }

    func evaluateInDocument(_ expression: String, timeout: Duration) async throws -> Any? {
        let expressionData = try JSONSerialization.data(withJSONObject: [expression])
        guard let expressionArray = String(bytes: expressionData, encoding: .utf8) else {
            throw PresentationPreparationError.renderingFailed
        }
        let expressionJSON = String(expressionArray.dropFirst().dropLast())
        return try await frameProbe.evaluateJavaScript(
            """
            (() => {
              const host = document.getElementById('oneview-svg-document');
              const svgWindow = host?.contentWindow;
              if (!svgWindow) throw new Error('SVG document is not ready');
              return svgWindow.eval(\(expressionJSON));
            })()
            """,
            in: webView,
            timeout: timeout
        )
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
          const host = document.getElementById('oneview-svg-document');
          const svgDocument = host?.contentDocument;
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
