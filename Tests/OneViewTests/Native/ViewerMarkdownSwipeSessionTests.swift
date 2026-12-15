import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import SwiftUI
import Testing
import WebKit

struct ViewerMarkdownSwipeSessionTests {
    @MainActor
    @Test("Markdown reuse preserves one swipe session across the changed document URL")
    func documentChangeDoesNotRestartTheSwipe() async throws {
        let fixture = try MarkdownSwipeSessionFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let viewer = ViewerModel()
        viewer.open(fixture.urls[0])
        try await waitUntil("first Markdown document and complete catalog") {
            viewer.textDocumentURL == fixture.urls[0] && viewer.catalog.count == 3
        }
        let window = makeViewerWindow(for: viewer)
        defer { window.orderOut(nil) }
        let webView = try await waitForWebView(in: window)
        _ = try await waitForDocument(fixture.sources[0], in: webView)

        try sendPrecise(.began, delta: 60, in: webView)
        try await waitUntil("second Markdown document from the swipe") {
            viewer.textDocumentURL == fixture.urls[1]
        }
        _ = try await waitForDocument(fixture.sources[1], in: webView)
        #expect(try findWebView(in: #require(window.contentView)) === webView)

        try sendPrecise(.changed, delta: 60, in: webView)
        try await settleArbitration(in: webView)
        #expect(viewer.textDocumentURL == fixture.urls[1])
        try finishSwipeTail(in: webView)
        try await settleArbitration(in: webView)

        try sendPrecise(.began, delta: 60, in: webView)
        try await waitUntil("third document from the next independent swipe") {
            viewer.textDocumentURL == fixture.urls[2]
        }
    }
}

private extension ViewerMarkdownSwipeSessionTests {
    @MainActor
    func makeViewerWindow(for viewer: ViewerModel) -> NSWindow {
        let rootView = ViewerScreen(
            viewer: viewer,
            controls: ViewerControls()
        )
        .environmentObject(viewer)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 760, height: 540),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = NSHostingController(rootView: rootView)
        NativeTestApplication.order(window)
        window.setContentSize(NSSize(width: 760, height: 540))
        return window
    }

    @MainActor
    func waitForWebView(in window: NSWindow) async throws -> TextDocumentWebView {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while clock.now < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            if let view = window.contentView.flatMap(findWebView) { return view }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(window.contentView.flatMap(findWebView))
    }

    @MainActor
    func findWebView(in root: NSView) -> TextDocumentWebView? {
        if let view = root as? TextDocumentWebView { return view }
        return root.subviews.lazy.compactMap(findWebView).first
    }

    @MainActor
    func waitForDocument(
        _ source: String,
        in webView: WKWebView
    ) async throws -> MermaidIntegrationState {
        try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "Markdown swipe-session document"
        ) { $0.source == source }
    }

    @MainActor
    func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(10),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        if !condition() { Issue.record("Timed out waiting for \(description)") }
    }

    @MainActor
    func settleArbitration(in webView: WKWebView) async throws {
        _ = try await MermaidDiagramIntegrationHarness.evaluate(webView, "document.readyState")
        try await Task.sleep(for: .milliseconds(30))
    }
}

private extension ViewerMarkdownSwipeSessionTests {
    @MainActor
    func finishSwipeTail(in webView: WKWebView) throws {
        try sendPrecise(.ended, delta: 0, in: webView)
        try sendMomentum(.begin, delta: 30, in: webView)
        try sendMomentum(.continuous, delta: 20, in: webView)
        try sendMomentum(.end, delta: 0, in: webView)
    }

    @MainActor
    func sendPrecise(
        _ phase: CGScrollPhase,
        delta: Int32,
        in webView: WKWebView
    ) throws {
        try webView.scrollWheel(with: scrollEvent(
            delta: delta,
            phase: phase,
            momentum: nil,
            webView: webView
        ))
    }

    @MainActor
    func sendMomentum(
        _ momentum: CGMomentumScrollPhase,
        delta: Int32,
        in webView: WKWebView
    ) throws {
        try webView.scrollWheel(with: scrollEvent(
            delta: delta,
            phase: nil,
            momentum: momentum,
            webView: webView
        ))
    }

    @MainActor
    func scrollEvent(
        delta: Int32,
        phase: CGScrollPhase?,
        momentum: CGMomentumScrollPhase?,
        webView: WKWebView
    ) throws -> NSEvent {
        let clientPoint = CGPoint(x: 20, y: 20)
        let viewPoint = CGPoint(
            x: clientPoint.x,
            y: webView.isFlipped ? clientPoint.y : webView.bounds.height - clientPoint.y
        )
        let window = try #require(webView.window)
        let screenPoint = window.convertPoint(toScreen: webView.convert(viewPoint, to: nil))
        let event = try #require(CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: 0,
            wheel2: delta,
            wheel3: 0
        ))
        if let phase {
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        }
        if let momentum {
            event.setIntegerValueField(
                .scrollWheelEventMomentumPhase,
                value: Int64(momentum.rawValue)
            )
        }
        event.flags = []
        let display = CGDisplayBounds(CGMainDisplayID())
        event.location = CGPoint(x: screenPoint.x, y: display.maxY - screenPoint.y)
        return try #require(NSEvent(cgEvent: event))
    }
}

private extension ViewerModel {
    var textDocumentURL: URL? {
        guard case let .presented(_, .text(presentation)) = state else { return nil }
        return presentation.document?.url
    }
}

private struct MarkdownSwipeSessionFixture {
    let directory: URL
    let urls: [URL]
    let sources = ["# First", "# Second", "# Third"]

    init() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-markdown-swipe-session-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        urls = try sources.enumerated().map { index, source in
            let url = directory.appendingPathComponent(String(format: "%02d.md", index + 1))
            try Data(source.utf8).write(to: url)
            return url
        }
    }
}
