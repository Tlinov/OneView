import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing
import WebKit

struct TextDocumentWindowZoomIntegrationTests {
    @MainActor
    @Test func commandWheelReflowsPlainTextAtTrueScaleAndKeepsItEditable() async throws {
        let fixture = makeFixture(
            format: .source(.plain),
            source: String(repeating: "Editable true-size text reflows with its window. ", count: 24)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "editable true-size text"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame
        let before = try await editorGeometry(in: webView)

        let wheel = try #require(CGEvent(
            scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0
        ))
        wheel.flags = .maskCommand
        try webView.scrollWheel(with: #require(NSEvent(cgEvent: wheel)))
        try await waitUntil("reflowed true-size text window") {
            fixture.window.frame.width > fittedFrame.width
                && webView.isDocumentViewportSettled
        }
        let after = try await editorGeometry(in: webView)

        #expect(abs(webView.magnification - 1) < 0.000_001)
        #expect(after.articleWidth > before.articleWidth)
        #expect(try await editorIsEditable(in: webView))
    }

    @MainActor
    @Test func textWindowZoomRoundTripRestoresItsExactFrameAndLayout() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: "# Reversible window\n\n> True-size content.\n\n## Section\n\nText."
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "reversible true-size document"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame
        let before = try await layoutMetrics(in: webView)

        webView.zoomDocument(by: 1.25)
        try await waitUntil("larger reversible text window") {
            fixture.window.frame != fittedFrame && webView.isDocumentViewportSettled
        }
        webView.zoomDocument(by: 0.8)
        try await waitUntil("restored reversible text window") {
            fixture.window.frame == fittedFrame && webView.isDocumentViewportSettled
        }
        let after = try await layoutMetrics(in: webView)

        #expect(abs(webView.magnification - 1) < 0.000_001)
        #expect(after.isApproximatelyEqual(to: before, tolerance: 0.5))
    }

    @MainActor
    @Test func subpixelWindowScaleRoundTripDoesNotDrift() async throws {
        let fixture = makeFixture(format: .markdown, source: "# Subpixel steps\n\nStable text.")
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "subpixel true-size document"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame
        let step: CGFloat = 1.0005

        for _ in 0 ..< 10 {
            webView.zoomDocument(by: step)
        }
        for _ in 0 ..< 10 {
            webView.zoomDocument(by: 1 / step)
        }
        try await waitUntil("subpixel true-size round trip") {
            fixture.window.frame == fittedFrame && webView.isDocumentViewportSettled
        }

        #expect(abs(webView.magnification - 1) < 0.000_001)
        #expect(fixture.window.frame == fittedFrame)
    }

    @MainActor
    @Test func fitCommandRestoresTheFittedTextWindow() async throws {
        let fixture = makeFixture(format: .markdown, source: "# Fitted window\n\nReadable text.")
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "recoverable true-size window"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame

        webView.zoomDocument(by: 1.25)
        try await waitUntil("expanded fitted text window") {
            fixture.window.frame != fittedFrame && webView.isDocumentViewportSettled
        }
        fixture.controls.perform(.fit)
        try await waitUntil("fitted true-size text window") {
            fixture.window.frame == fittedFrame && webView.isDocumentViewportSettled
        }

        #expect(abs(webView.magnification - 1) < 0.000_001)
        #expect(fixture.window.frame == fittedFrame)
    }
}
