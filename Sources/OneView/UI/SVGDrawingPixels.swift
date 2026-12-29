import AppKit
@preconcurrency import WebKit

/// One in-memory reply from WebKit's SVG image renderer. Only the pending region's
/// URL and exact RGBA byte count are accepted by this document's scheme handler.
@MainActor
final class SVGDrawingPixels {
    let url: URL
    let width: Int
    let height: Int
    private(set) var image: CGImage?

    init(documentURL: URL, width: Int, height: Int) {
        url = documentURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        self.width = width
        self.height = height
    }

    static func observeChanges(before expression: String) -> String {
        """
        if (!window.__oneviewDrawingObserver) {
          const observer = new MutationObserver(() => { window.__oneviewDrawingChanged = true; });
          observer.observe(document.documentElement, {
            subtree: true, childList: true, attributes: true, characterData: true
          });
          window.__oneviewDrawingObserver = observer;
        }
        \(expression)
        """
    }

    /// Draw the immutable SVG bytes at the requested pixel density. The canvas only
    /// allocates the visible rectangle, including when the document is much larger.
    static func render(
        in canvas: SVGCanvasView, handler: SVGResourceSchemeHandler,
        size: CGSize, rect: CGRect, backing: CGFloat
    ) async throws -> NSImage {
        guard let width = Int(exactly: (rect.width * backing).rounded()),
              let height = Int(exactly: (rect.height * backing).rounded()),
              width > 0, height > 0, width <= Int.max / height / 4
        else { throw PresentationPreparationError.renderingFailed }
        let reply = SVGDrawingPixels(documentURL: handler.sourceURL, width: width, height: height)
        handler.drawingPixels = reply
        defer { if handler.drawingPixels === reply { handler.drawingPixels = nil } }
        _ = try await canvas.frameProbe.callAsyncJavaScript(
            renderRegionScript, arguments: [
                "width": size.width, "height": size.height, "x": rect.minX, "y": rect.minY,
                "pixelWidth": width, "pixelHeight": height, "density": backing, "reply": reply.url.absoluteString,
            ], in: canvas.renderingView, timeout: canvas.documentReadyTimeout
        )
        guard let image = reply.image else { throw PresentationPreparationError.renderingFailed }
        return NSImage(cgImage: image, size: rect.size)
    }

    private static let renderRegionScript = """
    let decoded = window.__oneviewDrawingImage;
    const changed = window.__oneviewDrawingChanged || window.__oneviewDrawingObserver?.takeRecords().length;
    if (changed) {
      window.__oneviewDrawingChanged = false;
      const source = new XMLSerializer().serializeToString(document.documentElement);
      const url = URL.createObjectURL(new Blob([source], {type: 'image/svg+xml'}));
      const updated = new Image();
      updated.src = url;
      decoded = updated.decode().then(() => updated).finally(() => URL.revokeObjectURL(url));
    }
    if (!decoded) {
      const url = new URL(document.URL);
      url.search = 'opening-image';
      const image = new Image();
      image.src = url.href;
      decoded = image.decode().then(() => image);
    }
    window.__oneviewDrawingImage = decoded;
    let image;
    try {
      image = await decoded;
      if (!image?.naturalWidth || !image.naturalHeight) throw new Error('Empty SVG image');
    } catch (error) {
      if (window.__oneviewDrawingImage === decoded) {
        delete window.__oneviewDrawingImage;
        if (changed) window.__oneviewDrawingChanged = true;
      }
      throw error;
    }
    const canvas = document.createElementNS('http://www.w3.org/1999/xhtml','canvas');
    canvas.width = pixelWidth;
    canvas.height = pixelHeight;
    const context = canvas.getContext('2d');
    const sx = image.naturalWidth / width, sy = image.naturalHeight / height;
    context.drawImage(image, x * sx, y * sy, (pixelWidth / density) * sx, (pixelHeight / density) * sy,
                      0, 0, pixelWidth, pixelHeight);
    const pixels = context.getImageData(0, 0, pixelWidth, pixelHeight);
    await fetch(reply, {method: 'POST', body: pixels.data.buffer});
    """

    func receive(_ task: WKURLSchemeTask) -> Bool {
        let request = task.request
        guard request.url == url else { return false }
        guard request.httpMethod == "POST", image == nil, let data = request.httpBody,
              data.count == width * height * 4, let provider = CGDataProvider(data: data as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(
                  width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: width * 4, space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
              )
        else {
            task.didFailWithError(PresentationPreparationError.renderingFailed)
            return true
        }
        self.image = image
        task.didReceive(URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
        task.didFinish()
        return true
    }
}
