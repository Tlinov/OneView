import AppKit
import Foundation
@testable import OneView
import SwiftUI
import Testing
import WebKit

struct MarkdownEmbeddedScrollNavigationTests {
    @MainActor
    @Test("Wide code scrolls to its boundary before horizontal file navigation")
    func wideCodeBoundaryOwnsItsAvailableDirection() async throws {
        let source = "let value = \"\(String(repeating: "0123456789", count: 80))\""
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-wide-code-\(UUID().uuidString).swift")
        try Data(source.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = MarkdownNavigationRecorder()
        let window = makeWindow(source: source, url: url, recorder: recorder)
        defer { window.orderOut(nil) }
        let webView = try await waitForWebView(in: window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "wide code document"
        ) { $0.source == source }
        let metrics = try await codeMetrics(in: webView)
        #expect(metrics.maximum > 100)

        try await swipeCode(delta: 8, offset: metrics.maximum - 3, metrics: metrics, in: webView)
        try await settleScrollArbitration(in: webView)
        #expect(recorder.directions.isEmpty)

        try await swipeCode(delta: 1, offset: metrics.maximum, metrics: metrics, in: webView)
        try webView.scrollWheel(with: locatedScrollEvent(
            delta: 1,
            clientPoint: metrics.clientPoint,
            in: webView
        ))
        try await waitUntil("next file navigation at the right code boundary") {
            recorder.directions == [.next]
        }
        try await settleScrollArbitration(in: webView)
        #expect(recorder.directions == [.next])

        try await swipeCode(delta: 1, offset: 0, metrics: metrics, in: webView)
        try await settleScrollArbitration(in: webView)
        #expect(recorder.directions == [.next])

        try await swipeCode(delta: -1, offset: 0, metrics: metrics, in: webView)
        try await waitUntil("previous file navigation at the left code boundary") {
            recorder.directions == [.next, .previous]
        }
    }
}

private extension MarkdownEmbeddedScrollNavigationTests {
    @MainActor
    func makeWindow(
        source: String,
        url: URL,
        recorder: MarkdownNavigationRecorder
    ) -> NSWindow {
        let preview = TextDocumentFixtureView(
            source: source,
            presentationProfile: .source(.swift),
            documentURL: url,
            isEditable: true,
            navigateHorizontally: recorder.record,
            replaceSource: { _ in true }
        )
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 620, height: 460),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = NSHostingController(rootView: preview)
        NativeTestApplication.order(window)
        window.setContentSize(NSSize(width: 620, height: 460))
        return window
    }

    @MainActor
    func waitForWebView(in window: NSWindow) async throws -> TextDocumentWebView {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while clock.now < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            if let webView = window.contentView.flatMap(findWebView) {
                return webView
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(window.contentView.flatMap(findWebView))
    }

    @MainActor
    func findWebView(in root: NSView) -> TextDocumentWebView? {
        if let webView = root as? TextDocumentWebView { return webView }
        return root.subviews.lazy.compactMap(findWebView).first
    }

    @MainActor
    func codeMetrics(in webView: WKWebView) async throws -> CodeScrollMetrics {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            (() => {
              const scroller = document.querySelector('.cm-scroller');
              const line = document.querySelector('.cm-line');
              line.scrollIntoView({ block: 'center' });
              const rect = line.getBoundingClientRect();
              return JSON.stringify({
                clientX: rect.left + Math.min(rect.width / 2, 40),
                clientY: rect.top + rect.height / 2,
                maximum: scroller.scrollWidth - scroller.clientWidth
              });
            })()
            """
        )
        return try JSONDecoder().decode(CodeScrollMetrics.self, from: Data(json.utf8))
    }

    @MainActor
    func setCodeOffset(_ offset: CGFloat, in webView: WKWebView) async throws {
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            (() => {
              const scroller = document.querySelector('.cm-scroller');
              scroller.scrollLeft = \(offset);
              return String(scroller.scrollLeft);
            })()
            """
        )
    }

    @MainActor
    func swipeCode(
        delta: Int32,
        offset: CGFloat,
        metrics: CodeScrollMetrics,
        in webView: WKWebView
    ) async throws {
        try await setCodeOffset(offset, in: webView)
        try webView.scrollWheel(with: locatedScrollEvent(
            delta: delta,
            clientPoint: metrics.clientPoint,
            in: webView
        ))
    }

    @MainActor
    func settleScrollArbitration(in webView: WKWebView) async throws {
        _ = try await MermaidDiagramIntegrationHarness.evaluate(webView, "document.readyState")
        try await Task.sleep(for: .milliseconds(30))
    }

    @MainActor
    func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(2),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        if !condition() {
            Issue.record("Timed out waiting for \(description)")
        }
    }

    @MainActor
    func locatedScrollEvent(
        delta: Int32,
        clientPoint: CGPoint,
        in webView: WKWebView
    ) throws -> NSEvent {
        let viewPoint = CGPoint(
            x: clientPoint.x,
            y: webView.isFlipped ? clientPoint.y : webView.bounds.height - clientPoint.y
        )
        let windowPoint = webView.convert(viewPoint, to: nil)
        let window = try #require(webView.window)
        let screenPoint = window.convertPoint(toScreen: windowPoint)
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .line,
            wheelCount: 2,
            wheel1: 0,
            wheel2: delta,
            wheel3: 0
        ) else {
            throw LocatedScrollEventError.creationFailed
        }
        event.flags = []
        let mainDisplayBounds = CGDisplayBounds(CGMainDisplayID())
        event.location = CGPoint(
            x: screenPoint.x,
            y: mainDisplayBounds.maxY - screenPoint.y
        )
        return try #require(NSEvent(cgEvent: event))
    }
}

private struct CodeScrollMetrics: Decodable {
    let clientX: CGFloat
    let clientY: CGFloat
    let maximum: CGFloat

    var clientPoint: CGPoint {
        CGPoint(x: clientX, y: clientY)
    }
}

private final class MarkdownNavigationRecorder {
    private(set) var directions: [NavigationDirection] = []

    func record(_ direction: NavigationDirection) {
        directions.append(direction)
    }
}

private enum LocatedScrollEventError: Error {
    case creationFailed
}
