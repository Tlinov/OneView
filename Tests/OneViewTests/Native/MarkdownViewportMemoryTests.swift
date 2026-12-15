import AppKit
import Foundation
@testable import OneView
import SwiftUI
import Testing
import WebKit

@Suite(.serialized)
struct MarkdownViewportMemoryTests {
    @MainActor
    @Test func readingPositionOutlivesTheDestroyedViewportTransition() async throws {
        let url = URL(fileURLWithPath: "/tmp/remembered-scroll.md")
        let document = EditableTextDocument(
            url: url,
            format: .markdown,
            source: String(repeating: "A real CodeMirror reading line.\n\n", count: 400)
        )
        let memory = TextDocumentViewportMemory()
        let hostingView = NSHostingView(rootView: TextDocumentFixtureView(
            source: document.source,
            presentationProfile: document.format.presentationProfile,
            documentURL: document.url,
            viewportMemory: memory,
            isEditable: true,
            replaceSource: { document.replaceSource($0) }
        ))
        hostingView.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 520, height: 320),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let container = NSView(frame: window.contentRect(forFrameRect: window.frame))
        hostingView.frame = container.bounds
        hostingView.autoresizingMask = [.width, .height]
        container.addSubview(hostingView)
        window.contentView = container
        NativeTestApplication.order(window, asKey: true)
        defer { window.orderOut(nil) }
        let webView = try await waitForWebView(in: hostingView)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "viewport-memory document"
        ) { $0.commitCount >= 1 }
        try await waitUntil { webView.isDocumentViewportSettled }

        var leavingTransition: TextDocumentViewportTransition? =
            TextDocumentViewportTransition(memory: memory)
        _ = try await webView.evaluateJavaScript(
            "document.querySelector('.cm-scroller').scrollTop = 900"
        )
        leavingTransition?.capture(documentURL: url, in: webView)
        try await waitUntil { memory.offset(for: url) >= 899 }
        leavingTransition = nil

        _ = try await webView.evaluateJavaScript(
            "document.querySelector('.cm-scroller').scrollTop = 0"
        )
        let returningTransition = TextDocumentViewportTransition(memory: memory)
        let restoredOffset = returningTransition.prepare(
            documentID: "return",
            arriving: url,
            leaving: nil
        )
        try await webView.stageDocumentViewport(
            scrollOffset: restoredOffset,
            deadline: PresentationReadinessClock.continuous.deadline(after: .seconds(3))
        )
        returningTransition.acceptCommit(documentID: "return")
        try await waitUntil { webView.isDocumentViewportSettled }
        let visibleOffset = await webView.captureViewport()?.scrollOffset.y ?? 0
        #expect(visibleOffset >= 899)
    }

    @MainActor
    private func waitForWebView(in root: NSView) async throws -> TextDocumentWebView {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while clock.now < deadline {
            root.layoutSubtreeIfNeeded()
            if let webView = findWebView(in: root) { return webView }
            try await Task.sleep(for: .milliseconds(10))
        }
        return try #require(findWebView(in: root))
    }

    @MainActor
    private func findWebView(in root: NSView) -> TextDocumentWebView? {
        if let webView = root as? TextDocumentWebView { return webView }
        return root.subviews.lazy.compactMap(findWebView).first
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(20),
        _ condition: @escaping @MainActor () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while await !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await condition())
    }
}
