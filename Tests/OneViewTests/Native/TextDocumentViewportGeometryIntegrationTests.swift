import AppKit
import Darwin
@testable import OneView
@testable import OneViewApplication
import Testing
import WebKit

extension TextDocumentWindowZoomIntegrationTests {
    @MainActor
    @Test func repeatedZoomOutSaturatesAtReadableFloorAndNextZoomInRespondsImmediately() async throws {
        let fixture = makeFixture(
            format: .source(.plain),
            source: String(repeating: "The minimum viewport must remain fully covered.\n", count: 80)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "minimum-window document"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame

        for _ in 0 ..< 20 {
            fixture.controls.perform(.zoomOut)
            try await Task.sleep(for: .milliseconds(20))
        }
        try await waitUntil("minimum-window viewport") {
            webView.isDocumentViewportSettled && webView.magnification < 0.999
        }
        try await Task.sleep(for: .milliseconds(250))

        let evidence = try await minimumWindowEvidence(
            in: webView,
            fixture: fixture,
            fittedFrame: fittedFrame
        )

        let nativeRevision = webView.viewportController.transitionRevision
        webView.zoomDocument(by: 0.8)
        await Task.yield()
        #expect(webView.viewportController.transitionRevision == nativeRevision)
        #expect(try await viewportGeometry(in: webView).appliedRevision == evidence.rendererRevision)

        webView.zoomDocument(by: 1.25)
        try await waitForSettledViewport(
            in: webView,
            magnification: evidence.minimumMagnification * 1.25,
            description: "first zoom-in after minimum-window saturation"
        )
    }

    @MainActor
    @Test func rapidBoundaryReversalUsesTheAchievedFloorInsteadOfHiddenUndershoot() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: String(repeating: "The latest direction owns the visible scale.\n\n", count: 80)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "boundary-reversal document"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame
        let minimumFrameSize = fixture.window.frameRect(
            forContentRect: CGRect(origin: .zero, size: fixture.window.contentMinSize)
        ).size
        let minimumMagnification = max(
            minimumFrameSize.width / fittedFrame.width,
            minimumFrameSize.height / fittedFrame.height
        )

        for _ in 0 ..< 8 {
            webView.zoomDocument(by: 0.8)
        }
        webView.zoomDocument(by: 1.25)

        try await waitForSettledViewport(
            in: webView,
            magnification: minimumMagnification * 1.25,
            description: "rapid reversal from the readable floor"
        )
    }

    @MainActor
    @Test func zoomOutKeepsTheEditorCoupledToTheNativeWebViewAfterWebKitSettles() async throws {
        let fixture = makeFixture(
            format: .source(.plain),
            source: String(repeating: "The whole viewport must remain visible after zooming out.\n", count: 80),
            display: ViewerDisplayContext(
                visibleFrame: CGRect(x: 0, y: 25, width: 520, height: 736),
                backingScale: 2
            )
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "delayed WebKit zoom document"
        ) { $0.commitCount >= 1 }

        webView.zoomDocument(by: 1.625)
        try await waitUntil("detail zoom-in viewport") {
            webView.isDocumentViewportSettled
                && abs(webView.magnification - 1.625) < 0.000_01
        }

        webView.zoomDocument(by: 0.8)
        try await waitUntil("zoom-out viewport") {
            webView.isDocumentViewportSettled
                && abs(webView.magnification - 1.3) < 0.000_01
        }
        try await Task.sleep(for: .milliseconds(250))

        let viewport = try #require(await webView.captureViewport())
        let insets = webView.safeAreaInsets
        let expected = CGSize(
            width: (webView.bounds.width - insets.left - insets.right) / webView.magnification,
            height: (webView.bounds.height - insets.top - insets.bottom) / webView.magnification
        )
        let physicalScale = webView.magnification * fixture.window.backingScaleFactor
        #expect(
            abs(viewport.editorViewportSize.width - expected.width) * physicalScale <= 1
        )
        #expect(
            abs(viewport.editorViewportSize.height - expected.height) * physicalScale <= 1
        )
        let geometry = try await viewportGeometry(in: webView)
        #expect(geometry.pageIntersectsViewport)
        #expect(abs(geometry.scrollRemainderX) < 1)
        #expect(abs(geometry.scrollRemainderY) < 1)
    }

    @MainActor
    @Test func resizeInsideViewportCommitKeepsTheNewestZoom() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: String(repeating: "Every word must remain reachable after resize.\n\n", count: 80)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "resize-during-commit document"
        ) { $0.commitCount >= 1 }
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1800, height: 1400),
            backingScale: 2
        )
        let sizer = ViewerPresentationGeometryController()
        sizer.fitTextDocument(
            window: fixture.window,
            assetID: URL(fileURLWithPath: "/tmp/resize-during-commit.md"),
            display: display,
            force: true
        )
        var didResizeInsideCommit = false
        let windowScaler = sizer.textWindowScaler(for: fixture.window, display: display)
        webView.windowScaler = TextDocumentWindowScaler(
            resolveMagnification: windowScaler.resolveMagnification,
            plan: windowScaler.plan,
            commit: { plan in
                let scale = windowScaler.commit(plan)
                if !didResizeInsideCommit {
                    didResizeInsideCommit = true
                    let size = fixture.window.contentRect(forFrameRect: fixture.window.frame).size
                    fixture.window.setContentSize(CGSize(width: size.width + 120, height: size.height))
                    webView.zoomDocument(by: 1.25)
                }
                return scale
            }
        )

        webView.zoomDocument(by: 1.25)
        try await waitUntil("resize-during-commit viewport") {
            guard abs(webView.magnification - 1.5625) < 0.001,
                  let viewport = await webView.captureViewport()
            else { return false }
            let physicalScale = webView.magnification * fixture.window.backingScaleFactor
            return viewport.appliedRevision > 0
                && abs(viewport.editorViewportSize.width - viewport.visualViewportSize.width)
                * physicalScale <= 1
        }
    }

    @MainActor
    @Test func sixPointerAnchoredZoomsKeepOnePageAndARealCodeMirrorViewport() async throws {
        let anchorToken = "ANCHOR-TEXT-UNDER-POINTER"
        let beforeAnchor = String(repeating: "Readable paragraph before the anchor.\n\n", count: 12)
        let fixture = makeFixture(
            format: .markdown,
            source: "# Stable anchor\n\n" + beforeAnchor + anchorToken + " stays fixed.\n\n"
                + String(repeating: "Readable paragraph after the anchor.\n\n", count: 140)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "strict viewport zoom document"
        ) { $0.commitCount >= 1 }
        try await waitForSettledViewport(
            in: webView,
            magnification: 1,
            description: "initial strict viewport"
        )
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "document.querySelector('.cm-scroller').scrollTop = 200; 'scrolled'"
        )
        try await waitUntil("anchor text is visible") {
            await (try? textPoint(anchorToken, in: webView))?.isInsideViewport == true
        }

        let initial = try await viewportGeometry(in: webView)
        let pageWidth = initial.pageWidth
        var expectedMagnification: CGFloat = 1

        for step in 0 ..< 6 {
            let before = try await textPoint(anchorToken, in: webView)
            let anchor = CGPoint(
                x: before.screenX / before.viewportWidth,
                y: before.screenY / before.viewportHeight
            )
            expectedMagnification *= 1.25
            webView.zoomDocument(by: 1.25, viewportAnchor: anchor)
            try await waitForSettledViewport(
                in: webView,
                magnification: expectedMagnification,
                description: "strict zoom step \(step + 1)"
            )

            let geometry = try await viewportGeometry(in: webView)
            let after = try await textPoint(anchorToken, in: webView)
            let physicalScale = Double(webView.magnification * fixture.window.backingScaleFactor)
            expectStableGeometry(geometry, pageWidth: pageWidth, physicalScale: physicalScale)
            #expect(after.isInsideViewport)
            #expect(after.physicalAnchorError(from: before, anchor: anchor, scale: physicalScale) <= 1)
        }

        let detail = try await viewportGeometry(in: webView)
        #expect(detail.scrollWidth > detail.clientWidth)
        #expect(detail.horizontalScrollRange > 0)
    }

    @MainActor
    @Test func oneHundredRapidZoomEventsCommitOnlyTheNewestViewport() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: String(repeating: "Rapid zoom keeps this text visible.\n\n", count: 120)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "rapid viewport revision document"
        ) { $0.commitCount >= 1 }

        let factor: CGFloat = 1.002
        for _ in 0 ..< 100 {
            webView.zoomDocument(by: factor, viewportAnchor: CGPoint(x: 0.37, y: 0.44))
        }
        let expectedMagnification = CGFloat(Darwin.pow(Double(factor), 100))
        try await waitForSettledViewport(
            in: webView,
            magnification: expectedMagnification,
            description: "newest of 100 viewport revisions"
        )
        let settled = try await viewportGeometry(in: webView)

        let stale = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            const current = window.OneViewDocumentBridge.viewportState();
            const result = await window.OneViewDocumentBridge.prepareViewport({
              version: \(TextDocumentBridge.protocolVersion),
              revision: Math.max(1, current.appliedRevision - 1),
              pageWidth: current.pageWidth * 0.5,
              viewportWidth: current.viewportWidth * 0.5,
              viewportHeight: current.viewportHeight * 0.5,
              anchorX: 0.5,
              anchorY: 0.5,
              resetsCamera: false
            });
            return JSON.stringify(result);
            """
        )
        let afterStale = try await viewportGeometry(in: webView)
        #expect(stale.contains("stale"))
        #expect(afterStale == settled)
    }

    @MainActor
    @Test func jsonAndLongCodeUseTheSameStableUnwrappedViewport() async throws {
        let cases: [(TextDocumentFormat, String)] = [
            (
                .source(.json),
                "{\"items\":[\"" + String(repeating: "json-value-", count: 180) + "\"]}"
            ),
            (
                .source(.swift),
                "let longLine = \"" + String(repeating: "swift-value-", count: 180) + "\""
            ),
        ]

        for (format, source) in cases {
            let fixture = makeFixture(format: format, source: source)
            defer { fixture.window.orderOut(nil) }
            let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
            _ = try await MermaidDiagramIntegrationHarness.waitForState(
                webView,
                description: "unwrapped \(format.displayName) viewport"
            ) { $0.commitCount >= 1 }
            let initial = try await viewportGeometry(in: webView)

            for _ in 0 ..< 4 {
                webView.zoomDocument(by: 1.25, viewportAnchor: CGPoint(x: 0.5, y: 0.5))
            }
            try await waitForSettledViewport(
                in: webView,
                magnification: CGFloat(Darwin.pow(1.25, 4)),
                description: "unwrapped \(format.displayName) zoom"
            )
            let zoomed = try await viewportGeometry(in: webView)
            let wrapsLines = try await MermaidDiagramIntegrationHarness.evaluate(
                webView,
                "String(window.OneViewDocumentBridge.inspect().editor.profile.wrapsLines)"
            )

            #expect(wrapsLines == "false")
            #expect(abs(zoomed.pageWidth - initial.pageWidth) < 0.01)
            #expect(zoomed.pageIntersectsViewport)
            #expect(zoomed.scrollWidth > zoomed.clientWidth)
        }
    }

    private func expectStableGeometry(
        _ geometry: TextViewportGeometry,
        pageWidth: Double,
        physicalScale: Double
    ) {
        #expect(abs(geometry.scrollerWidth - geometry.visualWidth) * physicalScale <= 1)
        #expect(abs(geometry.scrollerHeight - geometry.visualHeight) * physicalScale <= 1)
        #expect(abs(geometry.pageWidth - pageWidth) < 0.01)
        #expect(geometry.pageIntersectsViewport)
        #expect(abs(geometry.scrollRemainderX) < 1)
        #expect(abs(geometry.scrollRemainderY) < 1)
    }

    @MainActor
    private func minimumWindowEvidence(
        in webView: TextDocumentWebView,
        fixture: TextZoomFixture,
        fittedFrame: CGRect
    ) async throws -> (minimumMagnification: CGFloat, rendererRevision: Int) {
        let viewport = try #require(await webView.captureViewport())
        let insets = webView.safeAreaInsets
        let expected = CGSize(
            width: (webView.bounds.width - insets.left - insets.right) / webView.magnification,
            height: (webView.bounds.height - insets.top - insets.bottom) / webView.magnification
        )
        let backingScale = fixture.window.backingScaleFactor
        let physicalScale = webView.magnification * backingScale
        #expect(abs(viewport.editorViewportSize.width - expected.width) * physicalScale <= 1)
        #expect(abs(viewport.editorViewportSize.height - expected.height) * physicalScale <= 1)

        let webViewFrame = webView.convert(webView.bounds, to: fixture.window.contentView)
        let contentBounds = try #require(fixture.window.contentView?.bounds)
        #expect(abs(webViewFrame.minX - contentBounds.minX) * backingScale <= 1)
        #expect(abs(webViewFrame.minY - contentBounds.minY) * backingScale <= 1)
        #expect(abs(webViewFrame.width - contentBounds.width) * backingScale <= 1)
        #expect(abs(webViewFrame.height - contentBounds.height) * backingScale <= 1)

        let surface = try await viewportSurfaceGeometry(in: webView)
        #expect(abs(surface.width - surface.editorWidth) * physicalScale <= 1)
        #expect(abs(surface.height - surface.editorHeight) * physicalScale <= 1)
        #expect(surface.backgroundColor == "rgba(0, 0, 0, 0)")
        #expect(surface.bodyBackgroundColor == "rgba(0, 0, 0, 0)")
        #expect(surface.backgroundImage == "none")

        let geometry = try await viewportGeometry(in: webView)
        let minimumMagnification = min(
            fixture.window.frame.width / fittedFrame.width,
            fixture.window.frame.height / fittedFrame.height
        )
        #expect(abs(webView.magnification - minimumMagnification) < 0.001)
        #expect(
            abs(geometry.pageWidth * Double(webView.magnification)
                - Double(webView.bounds.width)) * backingScale <= 1
        )
        #expect(geometry.pageIntersectsViewport)
        #expect(geometry.horizontalScrollRange <= 1)
        #expect(abs(geometry.scrollRemainderX) < 1)
        #expect(abs(geometry.scrollRemainderY) < 1)
        return (minimumMagnification, geometry.appliedRevision)
    }
}

private extension TextViewportPoint {
    func physicalAnchorError(from previous: Self, anchor: CGPoint, scale: Double) -> Double {
        let preservedX = screenX + previous.documentX - documentX
        let preservedY = screenY + previous.documentY - documentY
        return hypot(
            preservedX - Double(anchor.x) * viewportWidth,
            preservedY - Double(anchor.y) * viewportHeight
        ) * scale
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
          return {
            width: surface.width,
            height: surface.height,
            editorWidth: editor.width,
            editorHeight: editor.height,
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
    let backgroundColor: String
    let backgroundImage: String
    let bodyBackgroundColor: String
}
