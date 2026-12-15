import AppKit
import Foundation
@testable import OneView
import Testing
@preconcurrency import WebKit

@Suite(
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["ONEVIEW_FIDELITY_EVIDENCE"] == "1")
)
struct PresentationFidelityCorpusTests {
    @MainActor
    @Test func staticSVGMatchesAnIndependentWebKitReferenceAtOneTwoAndFourX() async throws {
        NativeTestApplication.prepareForVisibleEvidence()
        let fixture = try StaticVectorFidelityFixture()
        defer { fixture.remove() }
        let presentation = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.url),
            autoplay: false
        )
        let presentationWindow = makePresentationWindow(presentation)
        let reference = makeReferenceWebView()
        let referenceWindow = makeWindow(contentView: reference)
        let frameProbe = WebKitFrameProbe()
        let navigationDelegate = FidelityReferenceNavigationDelegate()
        reference.navigationDelegate = navigationDelegate
        defer {
            presentation.invalidate()
            reference.stopLoading()
            presentationWindow.orderOut(nil)
            referenceWindow.orderOut(nil)
        }
        let navigation = try #require(reference.loadFileURL(
            fixture.url,
            allowingReadAccessTo: fixture.url.deletingLastPathComponent()
        ))
        let navigationReceipt = frameProbe.navigationReceipt(for: navigation)
        navigationDelegate.install(navigationReceipt)
        try await presentation.prepare()
        try await frameProbe.waitForNavigation(navigationReceipt, timeout: .seconds(8))
        _ = try await frameProbe.animationFrameViewportReceipt(
            in: reference,
            timeout: .seconds(2)
        )
        _ = try await frameProbe.evaluateJavaScript(
            """
            const viewportStyle = new CSSStyleSheet();
            viewportStyle.replaceSync(`
              :root { overflow: hidden !important; }
              ::-webkit-scrollbar { width: 0; height: 0; display: none; }
            `);
            document.adoptedStyleSheets = [viewportStyle];
            true;
            """,
            in: reference,
            timeout: .seconds(2)
        )
        for scale in [CGFloat(1), 2, 4] {
            try await compareVectorPixels(
                scale: scale, presentation: presentation,
                reference: reference, referenceWindow: referenceWindow, probe: frameProbe
            )
        }
    }

    @MainActor
    private func compareVectorPixels(
        scale: CGFloat, presentation: SVGPresentationController,
        reference: WKWebView, referenceWindow: NSWindow, probe: WebKitFrameProbe
    ) async throws {
        let window = try #require(presentation.canvasView.window)
        let size = CGSize(width: 320 * scale, height: 180 * scale)
        window.setContentSize(size)
        presentation.canvasView.frame.size = size
        presentation.canvasView.layoutSubtreeIfNeeded()
        // The live canvas couples its viewport with WebKit page scale;
        // resizing a bare view alone is not the application's zoom path.
        presentation.canvasView.imageCanvasSetMagnification(scale, centeredAt: .zero)
        try await presentation.canvasView.imageCanvasConfirmWindowFrame(
            ImageCanvasWindowFrameRequest(rendererSize: size, documentRect: CGRect(origin: .zero, size: size))
        )
        #expect(abs(presentation.canvasView.renderingScale - scale) < 0.001)

        referenceWindow.setContentSize(size)
        reference.frame.size = size
        reference.layoutSubtreeIfNeeded()
        // Keep the authored SVG viewport in the independent reference too.
        // Changing CSS width instead would compare reflow against zoom.
        reference.setMagnification(scale, centeredAt: .zero)
        let referenceViewport = try await probe.animationFrameViewportReceipt(
            in: reference,
            timeout: .seconds(2)
        )
        #expect(abs(reference.magnification - scale) < 0.001)
        #expect(referenceViewport.width == 320)
        #expect(referenceViewport.height == 180)

        let actual = try await snapshot(findWebView(in: presentation.canvasView), probe: probe)
        let expected = try await snapshot(reference, probe: probe)
        #expect(actual.width == expected.width)
        #expect(actual.height == expected.height)
        #expect(rgba(actual) == rgba(expected))
    }

    @MainActor
    private func makePresentationWindow(
        _ presentation: SVGPresentationController
    ) -> NSWindow {
        let host = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 320, height: 180)
        )
        host.mount(.svg(presentation))
        return makeWindow(contentView: host)
    }

    @MainActor
    private func makeReferenceWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 320, height: 180),
            configuration: configuration
        )
        webView.underPageBackgroundColor = .clear
        return webView
    }

    @MainActor
    private func makeWindow(contentView: NSView) -> NSWindow {
        let window = NSWindow(
            contentRect: contentView.bounds,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = contentView
        window.backgroundColor = .clear
        NativeTestApplication.order(window)
        return window
    }

    @MainActor
    private func findWebView(in view: NSView) throws -> WKWebView {
        if let webView = view as? WKWebView { return webView }
        for subview in view.subviews {
            if let webView = try? findWebView(in: subview) { return webView }
        }
        throw PresentationPreparationError.renderingFailed
    }

    @MainActor
    private func snapshot(
        _ webView: WKWebView,
        probe: WebKitFrameProbe
    ) async throws -> CGImage {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        let image = try await probe.snapshot(
            of: webView,
            configuration: configuration,
            timeout: .seconds(2)
        )
        return try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }

    private func rgba(_ image: CGImage) -> Data {
        let bytesPerRow = image.width * 4
        var data = Data(count: bytesPerRow * image.height)
        data.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            context.draw(
                image,
                in: CGRect(x: 0, y: 0, width: image.width, height: image.height)
            )
        }
        return data
    }
}

@MainActor
private final class FidelityReferenceNavigationDelegate: NSObject, WKNavigationDelegate {
    private var receipt: WebKitFrameProbe.NavigationReceipt?

    func install(_ receipt: WebKitFrameProbe.NavigationReceipt) {
        self.receipt = receipt
    }

    func webView(_: WKWebView, didFinish navigation: WKNavigation!) {
        guard let navigation else { return }
        receipt?.resolveSuccess(for: navigation)
    }

    func webView(_: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        guard let navigation else { return }
        receipt?.resolveFailure(error, for: navigation)
    }

    func webView(
        _: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        guard let navigation else { return }
        receipt?.resolveFailure(error, for: navigation)
    }

    func webViewWebContentProcessDidTerminate(_: WKWebView) {
        receipt?.failForWebContentTermination()
    }
}

private struct StaticVectorFidelityFixture {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-vector-fidelity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("fidelity.svg")
        try Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="320" height="180" viewBox="0 0 320 180">
              <defs>
                <linearGradient id="paint" x1="0" y1="0" x2="1" y2="1">
                  <stop offset="0" stop-color="#64d2ff"/>
                  <stop offset="1" stop-color="#5e5ce6"/>
                </linearGradient>
                <filter id="soft"><feGaussianBlur stdDeviation="2.5"/></filter>
                <mask id="cut">
                  <rect width="320" height="180" fill="white"/>
                  <circle cx="160" cy="90" r="28" fill="black"/>
                </mask>
              </defs>
              <rect x="18" y="18" width="284" height="144" rx="30" fill="url(#paint)" mask="url(#cut)"/>
              <circle cx="160" cy="90" r="42" fill="#ff9f0a" opacity=".72" filter="url(#soft)"/>
              <svg x="110" y="65" width="100" height="50" viewBox="0 0 100 50">
                <text x="50" y="33" text-anchor="middle"
                      font-family="-apple-system" font-size="22" fill="white">OneView</text>
              </svg>
            </svg>
            """.utf8
        ).write(to: url)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}
