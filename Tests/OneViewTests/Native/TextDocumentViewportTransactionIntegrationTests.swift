import AppKit
import Foundation
@testable import OneView
import Testing

extension TextDocumentWindowZoomIntegrationTests {
    @MainActor
    @Test func pacedWindowGrowthNeverPublishesSplitNativeAndRendererViewports() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: String(repeating: "Paced input keeps one true-size viewport.\n\n", count: 160)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "paced true-size viewport"
        ) { $0.commitCount >= 1 }
        try await waitForSettledViewport(
            in: webView,
            magnification: 1,
            description: "initial paced true-size viewport"
        )

        var inputFinished = false
        let input = Task { @MainActor in
            for _ in 0 ..< 24 {
                webView.zoomDocument(by: 1.025)
                try? await Task.sleep(for: .milliseconds(6))
            }
            inputFinished = true
        }
        defer { input.cancel() }

        var maximumPhysicalViewportError: CGFloat = 0
        while !inputFinished || !webView.isDocumentViewportSettled {
            if let viewport = await capturePresentedViewport(in: webView) {
                let physicalScale = fixture.window.backingScaleFactor
                let sampleError = max(
                    abs(viewport.editorViewportSize.width - viewport.visualViewportSize.width)
                        * physicalScale,
                    abs(viewport.editorViewportSize.height - viewport.visualViewportSize.height)
                        * physicalScale
                )
                maximumPhysicalViewportError = max(maximumPhysicalViewportError, sampleError)
            }
            try await Task.sleep(for: .milliseconds(1))
        }

        #expect(maximumPhysicalViewportError <= 1)
        #expect(abs(webView.magnification - 1) < 0.000_001)
    }

    @MainActor
    private func capturePresentedViewport(
        in webView: TextDocumentWebView
    ) async -> TextDocumentViewportSnapshot? {
        guard let json = try? await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            await new Promise(resolve => {
              let finished = false;
              const finish = () => {
                if (finished) return;
                finished = true;
                resolve();
              };
              const frame = requestAnimationFrame(finish);
              setTimeout(() => {
                cancelAnimationFrame(frame);
                finish();
              }, 50);
            });
            return JSON.stringify(window.OneViewDocumentBridge.viewportState());
            """
        ), let data = json.data(using: .utf8),
        let value = try? JSONSerialization.jsonObject(with: data)
        else { return nil }
        return TextDocumentViewportSnapshot(bridgeValue: value)
    }
}
