import AppKit
import Foundation
@testable import OneView
import Testing
@preconcurrency import WebKit

@Suite(.serialized)
struct PresentationFidelityCorpusTests {
    @MainActor
    @Test func staticSVGMatchesAnIndependentWebKitReferenceAtOneTwoAndFourX() async throws {
        let fixture = try StaticVectorFidelityFixture()
        defer { fixture.remove() }
        let presentation = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.url),
            autoplay: false
        )
        let presentationWindow = makePresentationWindow(presentation)
        let reference = makeReferenceWebView()
        let referenceWindow = makeWindow(contentView: reference)
        defer {
            presentation.invalidate()
            reference.stopLoading()
            presentationWindow.orderOut(nil)
            referenceWindow.orderOut(nil)
        }
        reference.loadFileURL(
            fixture.url,
            allowingReadAccessTo: fixture.url.deletingLastPathComponent()
        )
        try await presentation.prepare()
        try await waitUntilReady(reference)

        for scale in [CGFloat(1), 2, 4] {
            let size = CGSize(width: 320 * scale, height: 180 * scale)
            presentationWindow.setContentSize(size)
            presentation.canvasView.frame.size = size
            presentation.canvasView.layoutSubtreeIfNeeded()
            presentation.canvasView.imageCanvasSetMagnification(scale, centeredAt: .zero)

            referenceWindow.setContentSize(size)
            reference.frame.size = size
            reference.layoutSubtreeIfNeeded()
            reference.setMagnification(scale, centeredAt: .zero)
            try await Task.sleep(for: .milliseconds(30))

            let actual = try await snapshot(findWebView(in: presentation.canvasView))
            let expected = try await snapshot(reference)
            #expect(actual.width == expected.width)
            #expect(actual.height == expected.height)
            #expect(rgba(actual) == rgba(expected))
        }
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
        window.orderFrontRegardless()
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
    private func waitUntilReady(_ webView: WKWebView) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(4))
        while clock.now < deadline {
            let ready = try? await webView.evaluateJavaScript(
                "document.readyState === 'complete'"
            ) as? Bool
            if ready == true { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw PresentationPreparationError.timedOut
    }

    @MainActor
    private func snapshot(_ webView: WKWebView) async throws -> CGImage {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        let image = try await webView.takeSnapshot(configuration: configuration)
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
