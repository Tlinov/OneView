import AppKit
import Darwin
import Foundation
@testable import OneView
import Testing

extension TextDocumentWindowZoomIntegrationTests {
    @MainActor
    @Test func pointerZoomRoundTripKeepsTheDocumentPointAtOneScreenPoint() async throws {
        let anchorToken = "SCREEN-ANCHORED-TEXT"
        let fixture = makeFixture(
            format: .markdown,
            source: "# Screen anchor\n\n"
                + String(repeating: "Readable paragraph before the anchor.\n\n", count: 12)
                + anchorToken + " stays under the fingers.\n\n"
                + String(repeating: "Readable paragraph after the anchor.\n\n", count: 120)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "screen-anchored document"
        ) { $0.commitCount >= 1 }
        try await waitForSettledViewport(
            in: webView,
            magnification: 1,
            description: "initial screen-anchored viewport"
        )
        fixture.window.setFrameOrigin(CGPoint(x: 400, y: 250))
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "document.querySelector('.cm-scroller').scrollTop = 200; 'scrolled'"
        )
        try await waitUntil("screen anchor text is visible") {
            await (try? textPoint(anchorToken, in: webView))?.isInsideViewport == true
        }

        let before = try await textPoint(anchorToken, in: webView)
        let anchor = CGPoint(
            x: before.screenX / before.viewportWidth,
            y: before.screenY / before.viewportHeight
        )
        let beforeScreenPoint = screenPoint(for: before, in: webView)

        var expectedMagnification: CGFloat = 1
        for factor in [CGFloat(1.25), CGFloat(0.8)] {
            expectedMagnification *= factor
            webView.zoomDocument(
                by: factor,
                viewportAnchor: anchor,
                screenAnchor: beforeScreenPoint
            )
            try await waitForSettledViewport(
                in: webView,
                magnification: expectedMagnification,
                description: "screen-anchored zoom round trip"
            )

            let current = try await textPoint(anchorToken, in: webView)
            let currentScreenPoint = screenPoint(for: current, in: webView)
            let physicalError = hypot(
                currentScreenPoint.x - beforeScreenPoint.x,
                currentScreenPoint.y - beforeScreenPoint.y
            ) * fixture.window.backingScaleFactor
            #expect(physicalError <= 1)
        }
    }

    @MainActor
    @Test func pacedPointerZoomNeverPublishesSplitNativeAndRendererViewports() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: String(repeating: "Paced input must keep one visible viewport.\n\n", count: 160)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "paced viewport document"
        ) { $0.commitCount >= 1 }
        try await waitForSettledViewport(
            in: webView,
            magnification: 1,
            description: "initial paced viewport"
        )

        var inputFinished = false
        let input = Task { @MainActor in
            for _ in 0 ..< 24 {
                webView.zoomDocument(by: 1.025, viewportAnchor: CGPoint(x: 0.23, y: 0.71))
                try? await Task.sleep(for: .milliseconds(6))
            }
            inputFinished = true
        }
        defer { input.cancel() }

        var maximumPhysicalViewportError: CGFloat = 0
        while !inputFinished || !webView.isDocumentViewportSettled {
            if let viewport = await capturePresentedViewport(in: webView) {
                let physicalScale = webView.magnification * fixture.window.backingScaleFactor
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

    @MainActor
    private func screenPoint(
        for point: TextViewportPoint,
        in webView: TextDocumentWebView
    ) -> CGPoint {
        let localPoint = CGPoint(
            x: webView.safeAreaInsets.left + point.screenX * webView.magnification,
            y: webView.safeAreaInsets.top + point.screenY * webView.magnification
        )
        let windowPoint = webView.convert(localPoint, to: nil)
        return webView.window?.convertPoint(toScreen: windowPoint) ?? .zero
    }
}
