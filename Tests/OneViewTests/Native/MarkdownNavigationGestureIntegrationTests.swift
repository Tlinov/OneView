import AppKit
import Foundation
@testable import OneView
import Testing
import WebKit

struct MarkdownSwipeSessionTests: MarkdownGestureTestSupport {
    @MainActor
    @Test("A same-document SwiftUI update preserves one precise swipe session")
    func sourceUpdateDoesNotRestartTheSwipe() async throws {
        let input = try MarkdownGestureInput(source: "# Initial document")
        defer { input.removeFixture() }
        let window = makeWindow(input: input)
        defer { window.orderOut(nil) }
        let webView = try await readyWebView(input: input, in: window)
        let host = try #require(window.contentView)

        // Complete the SwiftUI update on this turn of the main actor, before
        // WebKit can deliver the pending horizontal scroll decision.
        try sendPreciseSwipe(.began, delta: 60, at: CGPoint(x: 20, y: 20), in: webView)
        input.publish("# Updated during the swipe")
        host.needsLayout = true
        host.layoutSubtreeIfNeeded()
        try #require(input.renderedRevision == input.revision)
        try #require(input.directions.isEmpty)
        try await waitUntil("navigation from the pending swipe") {
            input.directions == [.next]
        }

        try sendPreciseSwipe(.changed, delta: 60, at: CGPoint(x: 20, y: 20), in: webView)
        try await settleArbitration(in: webView)
        #expect(input.directions == [.next])
        try sendPreciseSwipe(.ended, delta: 0, at: CGPoint(x: 20, y: 20), in: webView)
        try sendMomentum(.begin, delta: 40, at: CGPoint(x: 20, y: 20), in: webView)
        try sendMomentum(.continuous, delta: 30, at: CGPoint(x: 20, y: 20), in: webView)
        try sendMomentum(.end, delta: 0, at: CGPoint(x: 20, y: 20), in: webView)
        try await settleArbitration(in: webView)
        #expect(input.directions == [.next])
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "updated precise-swipe document",
            timeout: .seconds(15)
        ) { $0.source == input.source }
        try sendPreciseSwipe(.began, delta: 60, at: CGPoint(x: 20, y: 20), in: webView)
        try await waitUntil("next independent precise swipe") {
            input.directions == [.next, .next]
        }
    }

    @MainActor
    @Test("An unavailable scroll target keeps the current file and releases the next swipe")
    func failedHitTestDoesNotNavigate() async throws {
        let input = try MarkdownGestureInput(source: "# Keep this file")
        defer { input.removeFixture() }
        let window = makeWindow(input: input)
        defer { window.orderOut(nil) }
        let webView = try await readyWebView(input: input, in: window)
        let point = CGPoint(x: 20, y: 20)
        _ = try await webView.evaluateJavaScript(
            "document.elementFromPoint = () => { throw new Error('Hit testing failed') }; true"
        )
        try sendLineSwipe(delta: 1, at: point, in: webView)
        try await settleArbitration(in: webView)
        #expect(input.directions.isEmpty)

        _ = try await webView.evaluateJavaScript("delete document.elementFromPoint")
        try sendLineSwipe(delta: 1, at: point, in: webView)
        try await waitUntil("navigation after hit testing recovers") {
            input.directions == [.next]
        }
    }
}

struct MarkdownMagnifiedViewportGestureTests: MarkdownGestureTestSupport {
    @MainActor
    @Test("A magnified document pans within its range and navigates at its edge")
    func magnifiedViewportUsesItsFactualHorizontalRange() async throws {
        let source = "let value = \"\(String(repeating: "0123456789", count: 80))\""
        let input = try MarkdownGestureInput(source: source, profile: .source(.swift))
        defer { input.removeFixture() }
        let window = makeWindow(input: input)
        defer { window.orderOut(nil) }
        let webView = try await readyWebView(input: input, in: window)
        webView.setMagnification(1.5, centeredAt: .zero)
        #expect(abs(webView.magnification - 1.5) < 0.001)
        let metrics = try await codeMetrics(in: webView)
        #expect(metrics.maximum > 100)

        try await setCodeOffset(metrics.maximum - 100, in: webView)
        try sendPreciseSwipe(.began, delta: 60, at: metrics.clientPoint, in: webView)
        try await settleArbitration(in: webView)
        #expect(input.directions.isEmpty)
        try sendPreciseSwipe(.ended, delta: 0, at: metrics.clientPoint, in: webView)

        try await setCodeOffset(metrics.maximum, in: webView)
        try sendPreciseSwipe(.began, delta: 60, at: metrics.clientPoint, in: webView)
        try await waitUntil("file navigation at the magnified viewport edge") {
            input.directions == [.next]
        }
        let finalMetrics = try await codeMetrics(in: webView)
        #expect(finalMetrics.maximum > 100)
    }
}

struct MarkdownScaledScrollerGestureTests: MarkdownGestureTestSupport {
    @MainActor
    @Test("Scaled WebKit coordinates still hit a nested wide code scroller")
    func scaledNestedScrollerHitTestUsesCSSCoordinates() async throws {
        let source = "let value = \"\(String(repeating: "0123456789", count: 80))\""
        let input = try MarkdownGestureInput(source: source, profile: .source(.swift))
        defer { input.removeFixture() }
        let window = makeWindow(input: input)
        defer { window.orderOut(nil) }
        let webView = try await readyWebView(input: input, in: window)
        webView.setMagnification(0.75, centeredAt: .zero)
        let metrics = try await codeMetrics(in: webView)
        #expect(metrics.maximum > 100)

        try await setCodeOffset(metrics.maximum - 3, in: webView)
        try sendLineSwipe(delta: 8, at: metrics.clientPoint, in: webView)
        try await settleArbitration(in: webView)
        #expect(input.directions.isEmpty)

        try await setCodeOffset(metrics.maximum, in: webView)
        try sendLineSwipe(delta: 1, at: metrics.clientPoint, in: webView)
        try await waitUntil("navigation at the scaled code boundary") {
            input.directions == [.next]
        }
    }
}
