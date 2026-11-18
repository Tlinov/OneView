import Foundation
@preconcurrency import WebKit

/// WebKit paints a self-contained SVG image at the current display scale.
/// The authored document remains available for DOM access; a bounded bitmap
/// covers the first display and is reused for the persistent opening cache.
@MainActor
enum SVGOpeningImage {
    static let restoreAuthoredDrawing = "window.__oneviewOpeningImage?.restore()"

    static func install(in webView: WKWebView, size: CGSize, startsWithPreview: Bool) {
        let controller = webView.configuration.userContentController
        controller.addUserScript(WKUserScript(source: start, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        controller.addUserScript(WKUserScript(
            source: draw(size: size, startsWithPreview: startsWithPreview),
            injectionTime: .atDocumentEnd, forMainFrameOnly: true
        ))
    }

    private static let start = """
    (() => {
      if (typeof CSSStyleSheet !== 'function' || !('adoptedStyleSheets' in document)) return;
      const style = new CSSStyleSheet();
      style.replaceSync(':root > :not([data-oneview-opening-image]) { display: none !important; }');
      document.adoptedStyleSheets = [...document.adoptedStyleSheets, style];
      const image = new Image();
      const url = new URL(document.URL);
      url.search = 'opening-image';
      image.src = url.href;
      const decoded = image.decode().then(() => image, () => null);
      let finish;
      const ready = new Promise(resolve => { finish = resolve; });
      const opening = { decoded, ready, finish, painted: false, layer: null, restore() {
        if (window.__oneviewOpeningImage !== opening) return;
        clearTimeout(opening.timeout);
        document.adoptedStyleSheets = document.adoptedStyleSheets.filter(item => item !== style);
        opening.layer?.remove();
        finish(false);
        delete window.__oneviewOpeningImage;
      }};
      window.__oneviewOpeningImage = opening;
    })();
    """

    private static func draw(size: CGSize, startsWithPreview: Bool) -> String {
        """
        (async () => {
          const opening = window.__oneviewOpeningImage;
          if (!opening) return;
          opening.timeout = setTimeout(() => opening.restore(), 1200);
          try {
            const root = document.documentElement;
            const width = \(size.width), height = \(size.height);
            const image = await opening.decoded;
            if (window.__oneviewOpeningImage !== opening) return;
            if (!image) { opening.restore(); return; }
            image.style.cssText = 'display:block;width:100%;height:100%;object-fit:fill';
            const layer = document.createElementNS('http://www.w3.org/2000/svg', 'foreignObject');
            const matrix = root.getCTM().inverse();
            layer.setAttribute('data-oneview-opening-image', '');
            layer.setAttribute('aria-hidden', 'true');
            layer.setAttribute('pointer-events', 'none');
            layer.setAttribute('width', width);
            layer.setAttribute('height', height);
            layer.setAttribute('transform', `matrix(${[matrix.a,matrix.b,matrix.c,matrix.d,matrix.e,matrix.f]})`);
            if (\(startsWithPreview ? "true" : "false")) {
              const factor = Math.min(1, \(SVGOpeningImageCache.maximumDimension) / Math.max(width, height));
              const canvas = document.createElementNS('http://www.w3.org/1999/xhtml', 'canvas');
              canvas.width = Math.max(1, Math.round(width * factor));
              canvas.height = Math.max(1, Math.round(height * factor));
              canvas.style.cssText = 'display:block;width:100%;height:100%';
              canvas.getContext('2d').drawImage(image, 0, 0, canvas.width, canvas.height);
              opening.preview = canvas;
              layer.append(canvas);
            } else {
              layer.append(image);
            }
            opening.image = image;
            opening.layer = layer;
            root.append(layer);
            clearTimeout(opening.timeout);
            if (document.hidden) {
              // A hidden staging window has no display ticks. Native code proves the image by snapshot.
              opening.finish(true);
            } else {
              requestAnimationFrame(() => { opening.painted = true; opening.finish(true); });
              opening.timeout = setTimeout(() => opening.finish(true), 200);
            }
          } catch (_) { opening.restore(); }
        })();
        """
    }

    static func cacheKey(for source: SVGPreparedSource) -> String {
        let appearance = NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        let mode = appearance == .darkAqua ? "dark" : "light"
        return "\(source.contentHash)-\(mode)"
    }

    static func revealAndCache(in webView: WKWebView, key: String, cache: SVGOpeningImageCache) {
        let export = """
        const opening = window.__oneviewOpeningImage;
        if (!opening?.preview || opening.exported) return null;
        opening.exported = true;
        const canvas = opening.preview;
        const refine = () => {
          if (opening.layer.isConnected) opening.layer.replaceChildren(opening.image);
          opening.preview = null;
        };
        if (document.hidden) refine();
        else {
          requestAnimationFrame(() => requestAnimationFrame(refine));
          opening.timeout = setTimeout(() => { if (opening.preview) refine(); }, 150);
        }
        const blob = await new Promise(resolve => canvas.toBlob(resolve, 'image/png'));
        if (!blob) return null;
        const reader = new FileReader();
        return await new Promise(resolve => {
          reader.onload = () => resolve(reader.result);
          reader.onerror = () => resolve(null);
          reader.readAsDataURL(blob);
        });
        """
        webView.callAsyncJavaScript(export, arguments: [:], in: nil, in: .page) { result in
            guard case let .success(encoded as String) = result else { return }
            Task { await cache.store(encoded, for: key) }
        }
    }
}
