import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing
import WebKit

extension TextDocumentWindowZoomIntegrationTests {
    @MainActor
    @Test func growingTheTextWindowKeepsAuthoredTypeAtTrueScale() async throws {
        let fixture = makeFixture(
            format: .source(.plain),
            source: String(repeating: "True-size text reflows inside the window.\n", count: 120)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "true-size text document"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame
        let before = try await textScaleEvidence(in: webView)

        fixture.controls.perform(.zoomIn)
        try await waitUntil("larger true-size text window") {
            fixture.window.frame.width > fittedFrame.width
                && webView.isDocumentViewportSettled
        }
        let after = try await textScaleEvidence(in: webView)

        #expect(abs(webView.magnification - 1) < 0.000_001)
        #expect(before.fontSize == 17)
        #expect(after.fontSize == before.fontSize)
        #expect(after.viewportWidth > before.viewportWidth)
        #expect(after.pageWidth > before.pageWidth)
    }

    @MainActor
    @Test func textWindowUsesTheOrdinaryScreenBoundaryWithoutMovingTheReadingPosition() async throws {
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1800, height: 1400),
            backingScale: 2
        )
        let fixture = makeFixture(
            format: .markdown,
            source: String(repeating: "A long document keeps its reading position.\n\n", count: 400),
            display: display
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "screen-boundary text document"
        ) { $0.commitCount >= 1 }
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "document.querySelector('.cm-scroller').scrollTop = 420; 'scrolled'"
        )
        let before = try await textScaleEvidence(in: webView)

        for _ in 0 ..< 12 {
            webView.zoomDocument(by: 1.25)
        }
        try await waitUntil("ordinary maximum text window") {
            fixture.window.frame == display.visibleFrame
                && webView.isDocumentViewportSettled
        }
        let after = try await textScaleEvidence(in: webView)

        #expect(fixture.window.frame == display.visibleFrame)
        #expect(abs(webView.magnification - 1) < 0.000_001)
        #expect(abs(after.scrollTop - before.scrollTop) <= 1)
        #expect(abs(after.viewportWidth - Double(
            webView.bounds.width - webView.safeAreaInsets.left - webView.safeAreaInsets.right
        )) <= 1)
        #expect(abs(after.viewportHeight - Double(
            webView.bounds.height - webView.safeAreaInsets.top - webView.safeAreaInsets.bottom
        )) <= 1)
    }

    @MainActor
    private func textScaleEvidence(in webView: WKWebView) async throws -> TextScaleEvidence {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify((() => {
              const scroller = document.querySelector('.cm-scroller');
              const editor = document.querySelector('.cm-editor');
              const page = document.querySelector('.cm-content');
              return {
                fontSize: parseFloat(getComputedStyle(editor).fontSize),
                viewportWidth: scroller.getBoundingClientRect().width,
                viewportHeight: scroller.getBoundingClientRect().height,
                pageWidth: page.getBoundingClientRect().width,
                scrollTop: scroller.scrollTop
              };
            })())
            """
        )
        return try JSONDecoder().decode(
            TextScaleEvidence.self,
            from: #require(json.data(using: .utf8))
        )
    }
}

private struct TextScaleEvidence: Decodable {
    let fontSize: Double
    let viewportWidth: Double
    let viewportHeight: Double
    let pageWidth: Double
    let scrollTop: Double
}
