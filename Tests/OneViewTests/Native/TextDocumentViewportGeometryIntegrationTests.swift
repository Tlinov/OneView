import AppKit
import Darwin
@testable import OneView
@testable import OneViewApplication
import Testing
import WebKit

extension TextDocumentWindowZoomIntegrationTests {
    @MainActor
    @Test func repeatedZoomOutSaturatesTheWindowWhileTextStaysAtTrueScale() async throws {
        let fixture = makeFixture(
            format: .source(.plain),
            source: String(repeating: "The minimum true-size viewport remains complete.\n", count: 120)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "minimum true-size document"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame

        for _ in 0 ..< 20 {
            webView.zoomDocument(by: 0.8)
        }
        try await waitUntil("minimum true-size window") {
            webView.isDocumentViewportSettled
                && fixture.window.frame.width < fittedFrame.width
        }
        try await Task.sleep(for: .milliseconds(100))
        let minimumFrame = fixture.window.frame
        let rendererRevision = try await viewportGeometry(in: webView).appliedRevision
        let nativeRevision = webView.viewportController.transitionRevision

        webView.zoomDocument(by: 0.8)
        await Task.yield()
        #expect(webView.viewportController.transitionRevision == nativeRevision)
        #expect(try await viewportGeometry(in: webView).appliedRevision == rendererRevision)

        webView.zoomDocument(by: 1.25)
        try await waitUntil("first growth after minimum true-size window") {
            fixture.window.frame.width > minimumFrame.width
                && webView.isDocumentViewportSettled
        }
        #expect(abs(webView.magnification - 1) < 0.000_001)
    }

    @MainActor
    @Test func rapidBoundaryReversalStartsFromTheAchievedWindowFloor() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: String(repeating: "The latest direction owns the true-size window.\n\n", count: 120)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "true-size boundary reversal"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame

        for _ in 0 ..< 8 {
            webView.zoomDocument(by: 0.8)
        }
        webView.zoomDocument(by: 1.25)
        try await waitUntil("reversed true-size window") {
            webView.isDocumentViewportSettled
                && fixture.window.frame.width < fittedFrame.width
        }
        let minimumFrameSize = fixture.window.frameRect(
            forContentRect: CGRect(origin: .zero, size: fixture.window.contentMinSize)
        ).size

        #expect(fixture.window.frame.width > minimumFrameSize.width)
        #expect(abs(webView.magnification - 1) < 0.000_001)
    }

    @MainActor
    @Test func resizeInsideViewportCommitKeepsTheNewestWindowScale() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: String(repeating: "Every word remains reachable after resize.\n\n", count: 120)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "resize-during-commit true-size document"
        ) { $0.commitCount >= 1 }
        var didResizeInsideCommit = false
        let windowScaler = webView.windowScaler
        webView.windowScaler = TextDocumentWindowScaler(
            resolveMagnification: windowScaler.resolveMagnification,
            plan: windowScaler.plan,
            commit: { plan in
                let transition = windowScaler.commit(plan)
                if !didResizeInsideCommit {
                    didResizeInsideCommit = true
                    let size = fixture.window.contentRect(forFrameRect: fixture.window.frame).size
                    fixture.window.setContentSize(CGSize(width: size.width + 120, height: size.height))
                    webView.zoomDocument(by: 1.25)
                }
                return transition
            }
        )

        webView.zoomDocument(by: 1.25)
        try await waitUntil("newest true-size window after in-flight resize") {
            guard didResizeInsideCommit, webView.isDocumentViewportSettled,
                  let viewport = await webView.captureViewport()
            else { return false }
            return abs(viewport.editorViewportSize.width - viewport.visualViewportSize.width) <= 0.5
        }

        #expect(abs(webView.magnification - 1) < 0.000_001)
    }

    @MainActor
    @Test func anAdjustedWindowCommitReflowsToTheAchievedTrueSizeViewport() async throws {
        let fixture = makeFixture(
            format: .source(.plain),
            source: String(repeating: "The achieved window owns this line width.\n", count: 120)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "adjusted true-size document"
        ) { $0.commitCount >= 1 }
        let windowScaler = webView.windowScaler
        webView.windowScaler = TextDocumentWindowScaler(
            resolveMagnification: windowScaler.resolveMagnification,
            plan: windowScaler.plan,
            commit: { plan in
                let contentSize = CGSize(
                    width: max(fixture.window.contentMinSize.width, plan.contentSize.width - 140),
                    height: max(fixture.window.contentMinSize.height, plan.contentSize.height - 100)
                )
                let frameSize = fixture.window.frameRect(
                    forContentRect: CGRect(origin: .zero, size: contentSize)
                ).size
                fixture.window.setFrame(
                    CGRect(
                        x: plan.targetFrame.midX - frameSize.width / 2,
                        y: plan.targetFrame.midY - frameSize.height / 2,
                        width: frameSize.width,
                        height: frameSize.height
                    ),
                    display: false
                )
                return ViewerWindowZoomTransition(contentSize: contentSize)
            }
        )

        webView.zoomDocument(by: 1.25)
        try await waitUntil("adjusted true-size viewport") {
            webView.isDocumentViewportSettled
        }
        let geometry = try await viewportGeometry(in: webView)

        #expect(abs(geometry.scrollerWidth - geometry.visualWidth) <= 1)
        #expect(abs(geometry.pageWidth - geometry.scrollerWidth) <= 1)
        #expect(abs(webView.magnification - 1) < 0.000_001)
    }

    @MainActor
    @Test func oneHundredRapidZoomEventsCommitOnlyTheNewestWindowViewport() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: String(repeating: "Rapid true-size resize keeps this text visible.\n\n", count: 160)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "rapid true-size viewport"
        ) { $0.commitCount >= 1 }
        let factor: CGFloat = 1.002
        let targetMagnification = CGFloat(Darwin.pow(Double(factor), 100))
        let targetFrame = try #require(fixture.geometryController.planWindowScale(
            window: fixture.window,
            magnification: targetMagnification
        )?.targetFrame)

        for _ in 0 ..< 100 {
            webView.zoomDocument(by: factor)
        }
        try await waitUntil("newest of 100 true-size viewport revisions") {
            webView.isDocumentViewportSettled
        }
        let maximumFrameError = max(
            abs(fixture.window.frame.minX - targetFrame.minX),
            abs(fixture.window.frame.minY - targetFrame.minY),
            abs(fixture.window.frame.width - targetFrame.width),
            abs(fixture.window.frame.height - targetFrame.height)
        ) * fixture.window.backingScaleFactor
        #expect(maximumFrameError <= 1)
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
              anchorX: 0,
              anchorY: 0,
              resetsCamera: false
            });
            return JSON.stringify(result);
            """
        )

        #expect(stale.contains("stale"))
        #expect(try await viewportGeometry(in: webView) == settled)
        #expect(abs(webView.magnification - 1) < 0.000_001)
    }

    @MainActor
    @Test func jsonAndLongCodeReflowThroughTheSameTrueSizeViewport() async throws {
        let cases: [(TextDocumentFormat, String)] = [
            (.source(.json), "{\"items\":[\"" + String(repeating: "json-value-", count: 180) + "\"]}"),
            (.source(.swift), "let longLine = \"" + String(repeating: "swift-value-", count: 180) + "\""),
        ]

        for (format, source) in cases {
            let fixture = makeFixture(format: format, source: source)
            defer { fixture.window.orderOut(nil) }
            let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
            _ = try await MermaidDiagramIntegrationHarness.waitForState(
                webView,
                description: "unwrapped true-size \(format.displayName) viewport"
            ) { $0.commitCount >= 1 }
            let initial = try await viewportGeometry(in: webView)

            webView.zoomDocument(by: 1.25)
            try await waitUntil("larger true-size \(format.displayName) viewport") {
                guard webView.isDocumentViewportSettled else { return false }
                return await (try? self.viewportGeometry(in: webView))?.pageWidth
                    != initial.pageWidth
            }
            let zoomed = try await viewportGeometry(in: webView)
            let wrapsLines = try await MermaidDiagramIntegrationHarness.evaluate(
                webView,
                "String(window.OneViewDocumentBridge.inspect().editor.profile.wrapsLines)"
            )

            #expect(wrapsLines == "false")
            #expect(zoomed.pageWidth > initial.pageWidth)
            #expect(zoomed.pageIntersectsViewport)
            #expect(zoomed.scrollWidth > zoomed.clientWidth)
            #expect(abs(webView.magnification - 1) < 0.000_001)
        }
    }
}
