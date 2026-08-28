import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing
import WebKit

extension TextDocumentWindowZoomIntegrationTests {
    @MainActor
    @Test func zoomedOutTextPaintsThroughTheEntireNativeViewport() async throws {
        let fixture = makeFixture(
            format: .source(.plain),
            source: "[I] Jan 1 kernel: Boot CPU: AArch64 Processor [411fd090]"
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "painted minimum-window document"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame

        for _ in 0 ..< 20 {
            webView.zoomDocument(by: 0.8)
        }
        try await waitUntil("painted minimum-window viewport") {
            webView.isDocumentViewportSettled
                && fixture.window.frame.width < fittedFrame.width
        }
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "document.getElementById('document-editor').style.backgroundColor = 'rgb(17, 101, 203)'; 'ok'"
        )
        try await Task.sleep(for: .milliseconds(100))

        let surface = try await viewportSurfaceGeometry(in: webView)
        #expect(abs(webView.magnification - 1) < 0.000_001)
        #expect(surface.rootCoversSurface)
        #expect(surface.bodyCoversSurface)
        let snapshot = try await textViewportSnapshot(webView)
        #expect(isViewportCoverageColor(
            snapshot,
            column: snapshot.width - 2,
            row: snapshot.height / 2
        ))
        #expect(isViewportCoverageColor(snapshot, column: snapshot.width / 2, row: 2))
    }
}

@MainActor
func viewportSurfaceGeometry(in webView: WKWebView) async throws -> TextViewportSurfaceGeometry {
    let json = try await MermaidDiagramIntegrationHarness.evaluate(
        webView,
        """
        JSON.stringify((() => {
          const surface = document.getElementById('document-editor').getBoundingClientRect();
          const editor = document.querySelector('.cm-editor').getBoundingClientRect();
          const root = document.documentElement.getBoundingClientRect();
          const body = document.body.getBoundingClientRect();
          const covers = (container) => container.left <= surface.left + 0.01
            && container.top <= surface.top + 0.01
            && container.right + 0.01 >= surface.right
            && container.bottom + 0.01 >= surface.bottom;
          return {
            width: surface.width,
            height: surface.height,
            editorWidth: editor.width,
            editorHeight: editor.height,
            rootCoversSurface: covers(root),
            bodyCoversSurface: covers(body),
            backgroundColor: getComputedStyle(document.getElementById('document-editor')).backgroundColor,
            backgroundImage: getComputedStyle(document.getElementById('document-editor')).backgroundImage,
            bodyBackgroundColor: getComputedStyle(document.body).backgroundColor
          };
        })())
        """
    )
    return try JSONDecoder().decode(
        TextViewportSurfaceGeometry.self,
        from: #require(json.data(using: .utf8))
    )
}

struct TextViewportSurfaceGeometry: Codable {
    let width: Double
    let height: Double
    let editorWidth: Double
    let editorHeight: Double
    let rootCoversSurface: Bool
    let bodyCoversSurface: Bool
    let backgroundColor: String
    let backgroundImage: String
    let bodyBackgroundColor: String
}

@MainActor
private func textViewportSnapshot(_ webView: WKWebView) async throws -> CGImage {
    let configuration = WKSnapshotConfiguration()
    configuration.rect = webView.bounds
    let image = try await withCheckedThrowingContinuation { continuation in
        webView.takeSnapshot(with: configuration) { image, error in
            if let image {
                continuation.resume(returning: image)
            } else {
                continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
            }
        }
    }
    return try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
}

private func isViewportCoverageColor(
    _ image: CGImage,
    column: Int,
    row: Int
) -> Bool {
    let bitmap = NSBitmapImageRep(cgImage: image)
    guard let color = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB) else {
        return false
    }
    return color.redComponent < 0.2
        && color.greenComponent > 0.25
        && color.blueComponent > 0.65
}
