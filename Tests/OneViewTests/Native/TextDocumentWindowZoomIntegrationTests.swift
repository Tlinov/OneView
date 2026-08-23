import AppKit
import Darwin
import Foundation
@testable import OneView
@testable import OneViewApplication
import SwiftUI
import Testing
import WebKit

struct TextDocumentWindowZoomIntegrationTests {
    @MainActor
    @Test func markdownZoomExpandsTheWindowBeforeBecomingViewportDetail() async throws {
        let fixture = makeFixture(format: .markdown, source: "# Document\n\nReadable text")
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "command-zoom document"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame

        fixture.controls.perform(.zoomIn)
        try await waitUntil("Markdown window and text magnification") {
            fixture.window.frame.width > fittedFrame.width && webView.magnification > 1
        }

        #expect(abs(webView.magnification - 1.25) < 0.001)
        #expect(fixture.window.frame.width > fittedFrame.width)
    }

    @MainActor
    @Test func plainTextZoomExpandsTheWindowAndItsEditableType() async throws {
        let fixture = makeFixture(format: .source(.plain), source: "Editable text")
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "plain-text CodeMirror"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame
        let before = try await editorGeometry(in: webView)

        fixture.controls.perform(.zoomIn)
        try await waitUntil("plain-text window and viewport magnification") {
            fixture.window.frame.width > fittedFrame.width
                && webView.magnification > 1
        }

        let after = try await editorGeometry(in: webView)
        #expect(abs(webView.magnification - 1.25) < 0.001)
        #expect(after.hasStableWidths(comparedTo: before))
        #expect(try await editorIsEditable(in: webView))
    }

    @MainActor
    @Test func plainTextZoomKeepsItsLayoutAndReturnsExactlyFromDetail() async throws {
        let fixture = makeFixture(
            format: .source(.plain),
            source: String(repeating: "A stable logical line with enough text to expose reflow. ", count: 12)
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "stable plain-text layout"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame
        let geometry = try await editorGeometry(in: webView)

        for _ in 0 ..< 6 {
            let previous = webView.magnification
            fixture.controls.perform(.zoomIn)
            try await waitUntil("plain-text detail zoom in") {
                webView.magnification > previous + 0.001
            }
        }
        #expect(webView.magnification > 3)
        #expect(fixture.window.frame.height == 1400)
        #expect(try await (editorGeometry(in: webView)).hasStableWidths(comparedTo: geometry))

        for _ in 0 ..< 6 {
            let previous = webView.magnification
            fixture.controls.perform(.zoomOut)
            try await waitUntil("plain-text detail zoom out") {
                webView.magnification < previous - 0.001
            }
        }
        try await waitForSettledViewport(
            in: webView,
            magnification: 1,
            description: "plain-text exact zoom return"
        )
        #expect(abs(webView.magnification - 1) < 0.000_001)
        #expect(fixture.window.frame == fittedFrame)
        let returnedGeometry = try await editorGeometry(in: webView)
        #expect(returnedGeometry.isApproximatelyEqual(to: geometry, tolerance: 0.5))
    }

    @MainActor
    @Test func repeatedMarkdownZoomPreservesTheA4ViewportShapeAtTheDisplayEdge() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: "# Relational Balance Transformation\n\nReadable document structure"
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "A4 zoom document"
        ) { $0.commitCount >= 1 }
        let fittedContent = fixture.window.contentRect(forFrameRect: fixture.window.frame).size

        var previousMagnification = webView.magnification
        for step in 0 ..< 6 {
            let expectedMinimum = previousMagnification + 0.001
            fixture.controls.perform(.zoomIn)
            try await waitUntil("text zoom step \(step + 1)") {
                webView.magnification > expectedMinimum
            }
            previousMagnification = webView.magnification
        }

        let zoomedContent = fixture.window.contentRect(forFrameRect: fixture.window.frame).size
        #expect(webView.magnification > 2)
        #expect(abs(zoomedContent.width / zoomedContent.height
                - fittedContent.width / fittedContent.height) < 0.001)
        #expect(fixture.window.frame.height == 1400)
        #expect(fixture.window.frame.width < 1800)
    }

    @MainActor
    @Test func markdownKeepsOneLogicalLayoutAcrossWindowAndDetailZoom() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: """
            # Relational Balance Transformer

            > A long paragraph that used to reflow while the window and WebKit magnification grew \
            together. This sentence deliberately crosses the old wrapping threshold.

            ## Next section

            Readable text.
            """
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "stable-layout zoom document"
        ) { $0.commitCount >= 1 }
        let before = try await layoutMetrics(in: webView)

        for _ in 0 ..< 30 {
            webView.zoomDocument(by: 1.02, viewportAnchor: CGPoint(x: 0.31, y: 0.42))
        }
        let expectedMagnification = CGFloat(Darwin.pow(1.02, 30))
        try await waitForSettledViewport(
            in: webView,
            magnification: expectedMagnification,
            description: "coalesced detail zoom"
        )
        let after = try await layoutMetrics(in: webView)

        #expect(webView.magnification > 1.7)
        #expect(fixture.window.frame.height == 1400)
        #expect(abs(after.articleWidth - before.articleWidth) < 0.01)
        #expect(abs(after.headingWidth - before.headingWidth) < 0.01)
    }

    @MainActor
    @Test func markdownZoomRoundTripIsExactAcrossTheWindowDetailBoundary() async throws {
        let fixture = makeFixture(
            format: .markdown,
            source: "# Reversible viewport\n\n> Stable content.\n\n## Section\n\nText."
        )
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "reversible zoom document"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame
        let before = try await layoutMetrics(in: webView)
        let step: CGFloat = 1.02

        for _ in 0 ..< 30 {
            webView.zoomDocument(by: step)
        }
        for _ in 0 ..< 30 {
            webView.zoomDocument(by: 1 / step)
        }
        let after = try await layoutMetrics(in: webView)

        #expect(abs(webView.magnification - 1) < 0.000_001)
        #expect(abs(fixture.window.frame.minX - fittedFrame.minX) < 0.01)
        #expect(abs(fixture.window.frame.minY - fittedFrame.minY) < 0.01)
        #expect(abs(fixture.window.frame.width - fittedFrame.width) < 0.01)
        #expect(abs(fixture.window.frame.height - fittedFrame.height) < 0.01)
        #expect(after == before)
    }

    @MainActor
    @Test func subpixelZoomStepsDoNotInventWindowAnchorsOrDrift() async throws {
        let fixture = makeFixture(format: .markdown, source: "# Subpixel steps\n\nStable text.")
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "subpixel zoom document"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame
        let step: CGFloat = 1.0005

        for _ in 0 ..< 10 {
            webView.zoomDocument(by: step)
        }
        for _ in 0 ..< 10 {
            webView.zoomDocument(by: 1 / step)
        }

        #expect(abs(webView.magnification - 1) < 0.000_001)
        #expect(fixture.window.frame == fittedFrame)
    }

    @MainActor
    @Test func fitCommandRestoresTextFromDetailZoom() async throws {
        let fixture = makeFixture(format: .markdown, source: "# Recoverable zoom\n\nReadable text.")
        defer { fixture.window.orderOut(nil) }
        let webView = try await waitForSubview(TextDocumentWebView.self, in: fixture.window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "recoverable zoom document"
        ) { $0.commitCount >= 1 }
        let fittedFrame = fixture.window.frame

        for _ in 0 ..< 8 {
            fixture.controls.perform(.zoomIn)
        }
        try await waitUntil("detail zoom") { webView.magnification > 1.001 }
        fixture.controls.perform(.fit)
        try await waitUntil("fitted text document") {
            abs(webView.magnification - 1) < 0.000_001 && fixture.window.frame == fittedFrame
        }

        #expect(abs(webView.magnification - 1) < 0.000_001)
        #expect(fixture.window.frame == fittedFrame)
    }
}
