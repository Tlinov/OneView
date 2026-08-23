import AppKit
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
@testable import OneView
@preconcurrency import PDFKit
import Testing
@preconcurrency import WebKit

@Suite(
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["ONEVIEW_FIDELITY_EVIDENCE"] == "1")
)
struct PresentationFidelitySVGEmbeddedFontTests {
    @MainActor
    @Test func isolatedWebKitLoadsAnEmbeddedFontBeforeTheExactFrame() async throws {
        let svg = try makeEmbeddedFontFixture()
        let directory = svg.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        let presentation = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(svg),
            autoplay: false
        )
        let host = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 240, height: 100)
        )
        let window = makeFidelityWindow(contentView: host)
        host.mount(.svg(presentation))
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        try await presentation.prepare()
        let webView = try findFidelityWebView(in: presentation.canvasView)
        let probe = WebKitFrameProbe()
        let value = try await probe.callAsyncJavaScript(
            """
            const faces = await document.fonts.load('54px FidelityEmbedded', 'OneView');
            await document.fonts.ready;
            const glyph = document.getElementById('glyph');
            return {
              loaded: faces.length === 1 && faces[0].status === 'loaded',
              loadedFamily: faces[0]?.family || '',
              family: getComputedStyle(glyph).fontFamily,
              width: glyph.getBBox().width
            };
            """,
            in: webView,
            timeout: .seconds(2)
        )
        let payload = try #require(value as? [String: Any])
        #expect(payload["loaded"] as? Bool == true)
        #expect(payload["loadedFamily"] as? String == "FidelityEmbedded")
        #expect((payload["family"] as? String)?.contains("FidelityEmbedded") == true)
        #expect((payload["width"] as? NSNumber)?.doubleValue ?? 0 > 0)
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        _ = try await probe.snapshot(of: webView, configuration: configuration, timeout: .seconds(2))
    }

    private func makeEmbeddedFontFixture() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-svg-font-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let font = URL(fileURLWithPath: "/System/Library/Fonts/SFNS.ttf")
        guard FileManager.default.isReadableFile(atPath: font.path) else {
            throw PresentationPreparationError.unreadable
        }
        try FileManager.default.copyItem(
            at: font,
            to: directory.appendingPathComponent("EmbeddedSystemFont.ttf")
        )
        let svg = directory.appendingPathComponent("font.svg")
        try Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="240" height="100" viewBox="0 0 240 100">
              <style>
                @font-face { font-family: FidelityEmbedded; src: url('EmbeddedSystemFont.ttf') format('truetype'); }
                text { font-family: FidelityEmbedded; font-size: 54px; }
              </style>
              <text id="glyph" x="20" y="70">OneView</text>
            </svg>
            """.utf8
        ).write(to: svg)
        return svg
    }
}
