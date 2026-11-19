import Foundation
@preconcurrency import WebKit

struct SVGRuntimeState: Equatable {
    /// Cached opening images are admitted only for static, self-contained drawings.
    static let selfContainedDrawing = Self(
        ready: true, hasAnimation: false, hasInteraction: false, hasLoadedContentPaint: false
    )

    let ready: Bool
    let hasAnimation: Bool
    let hasInteraction: Bool
    let hasLoadedContentPaint: Bool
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
        if usesOpeningImage {
            SVGOpeningImage.install(
                in: webView, size: source.sourceGeometry.naturalPointSize(backingScale: 1)
            )
        }
        webView.configuration.userContentController.addUserScript(
            WKUserScript(source: Self.viewportStyle, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
    }

    func prepareFirstCompositorFrame(
        deadline: PresentationReadinessDeadline, alreadyPainted: Bool,
        didPaint: ((NSImage) -> Void)? = nil
    ) async throws {
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "FirstExactFrame",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("FirstExactFrame", interval) }

        let bounds = webView.bounds
        guard bounds.width > 0, bounds.height > 0 else {
            throw PresentationPreparationError.renderingFailed
        }
        if alreadyPainted, didPaint == nil {
            let viewport = try await frameProbe.animationFrameViewportReceipt(
                in: webView, timeout: deadline.remaining()
            )
            let tolerance = 1 / max(webView.window?.backingScaleFactor ?? 1, 1) + 0.001
            if abs(viewport.width - bounds.width) <= tolerance, abs(viewport.height - bounds.height) <= tolerance {
                try deadline.check()
                return
            }
        }
        try await frameProbe.confirmCompositorFrame(
            in: webView, rect: webView.bounds, timeout: deadline.remaining(), didPaint: didPaint
        )
        try deadline.check()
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
        if usesOpeningImage {
            _ = try await frameProbe.callAsyncJavaScript(
                "return await window.__oneviewOpeningImage?.ready ?? false;",
                in: webView, timeout: deadline.remaining()
            )
        }
        let value = try await frameProbe.evaluateJavaScript(
            stateScript,
            in: webView,
            timeout: deadline.remaining()
        )
        try deadline.check()
        guard let payload = value as? [String: Any] else {
            return SVGRuntimeState(
                ready: false, hasAnimation: false, hasInteraction: false, hasLoadedContentPaint: false
            )
        }
        return SVGRuntimeState(
            ready: payload["ready"] as? Bool ?? false,
            hasAnimation: payload["hasAnimation"] as? Bool ?? false,
            hasInteraction: payload["hasInteraction"] as? Bool ?? false,
            hasLoadedContentPaint: payload["hasLoadedContentPaint"] as? Bool ?? false
        )
    }

    private static let viewportStyle = """
    (() => {
    if (!window.__oneviewViewportStyle
        && typeof CSSStyleSheet === 'function'
        && 'adoptedStyleSheets' in document) {
      const sheet = new CSSStyleSheet();
      sheet.replaceSync('::-webkit-scrollbar { width: 0; height: 0; display: none; }');
      document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
      window.__oneviewViewportStyle = sheet;
    }
    })()
    """

    private var stateScript: String {
        let authoredScript = allowsJavaScript && hasAuthoredScript
        let mayHaveSMIL = hasDeclarativeAnimation || authoredScript || (allowsJavaScript && hasAuthoredInteraction)
        return """
        (() => {
          const root = document.documentElement;
          const opening = \(usesOpeningImage ? "window.__oneviewOpeningImage" : "null");
          if ((opening && !opening.image) || document.readyState !== 'complete'
              || !root
              || root.localName?.toLowerCase() !== 'svg') {
            return { ready: false, hasAnimation: false, hasInteraction: false };
          }
          const mayHaveInteraction = \(hasAuthoredInteraction || authoredScript ? "true" : "false");
          const mayHaveSMIL = \(mayHaveSMIL ? "true" : "false");
          const smil = mayHaveSMIL && document.querySelector('animate, animateMotion, animateTransform, set');
          const animations = document.getAnimations ? document.getAnimations() : [];
          const authoredLink = mayHaveInteraction && (document.querySelector('[tabindex], foreignObject')
            || Array.from(document.querySelectorAll('a')).some(link =>
              link.hasAttribute('href')
              || link.hasAttributeNS('http://www.w3.org/1999/xlink', 'href')
            ));
          const authoredScript = \(authoredScript ? "true" : "false");
          const authoredHandler = mayHaveInteraction && \(allowsJavaScript ? "true" : "false")
            && Array.from(document.querySelectorAll('*')).some(element =>
              Array.from(element.attributes || []).some(attribute =>
                attribute.name.toLowerCase().startsWith('on')
              )
            );
          const interactiveStyle = Array.from(document.styleSheets || []).some(sheet => {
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
          const navigation = performance.getEntriesByType('navigation')[0];
          const paint = performance.getEntriesByName('first-contentful-paint', 'paint')[0];
          return {
            ready: true,
            hasLoadedContentPaint: Boolean(opening?.painted || (window.__oneviewViewportStyle
              && navigation?.loadEventEnd > 0
              && paint?.startTime >= navigation.loadEventEnd && document.fonts?.status === 'loaded'
              && performance.getEntriesByType('resource').length === 0)),
            hasAnimation: Boolean(smil || animations.length),
            hasInteraction: Boolean(
              authoredLink || authoredScript || authoredHandler || interactiveStyle
            )
          };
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
        isWindowMorphing: Bool,
        deadline: PresentationReadinessDeadline
    ) async throws {
        if hasAnimation {
            try await synchronizePlayback(isPlaying: isPlaying, deadline: deadline)
        }
        if isWindowMorphing {
            try await synchronizeMorph(isWindowMorphing: true, deadline: deadline)
        }
    }

    func synchronizeMorph(
        isWindowMorphing: Bool,
        deadline: PresentationReadinessDeadline
    ) async throws {
        _ = try await frameProbe.evaluateJavaScript(
            morphScript(isWindowMorphing: isWindowMorphing),
            in: webView,
            timeout: deadline.remaining()
        )
        try deadline.check()
    }

    func applyPlayback(isPlaying: Bool) {
        webView.evaluateJavaScript(playbackScript(isPlaying: isPlaying)) { _, _ in }
    }

    func applyMorph(isWindowMorphing: Bool) {
        webView.evaluateJavaScript(morphScript(isWindowMorphing: isWindowMorphing)) { _, _ in }
    }

    private func playbackScript(isPlaying: Bool) -> String {
        """
        (() => {
          const root = document.documentElement;
          const playing = \(isPlaying ? "true" : "false");
          if (playing) root?.unpauseAnimations?.();
          else root?.pauseAnimations?.();
          for (const animation of (document.getAnimations?.() || [])) {
            if (playing) animation.play(); else animation.pause();
          }
        })()
        """
    }

    private func morphScript(isWindowMorphing: Bool) -> String {
        """
        (() => {
          const root = document.documentElement;
          if (!root) return;
          if (\(isWindowMorphing ? "true" : "false")) {
            if (!Object.prototype.hasOwnProperty.call(window, '__oneviewAspectRatio')) {
              window.__oneviewAspectRatio = root.hasAttribute('preserveAspectRatio')
                ? root.getAttribute('preserveAspectRatio') : null;
            }
            root.setAttribute('preserveAspectRatio', 'none');
          } else if (Object.prototype.hasOwnProperty.call(window, '__oneviewAspectRatio')) {
            if (window.__oneviewAspectRatio === null) root.removeAttribute('preserveAspectRatio');
            else root.setAttribute('preserveAspectRatio', window.__oneviewAspectRatio);
            delete window.__oneviewAspectRatio;
          }
        })()
        """
    }
}
