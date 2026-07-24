import AppKit
import Foundation
@testable import Imagen
import Testing
import WebKit

@Suite(.serialized)
struct MarkdownViewportMemoryTests {
    @MainActor
    @Test func readingPositionOutlivesTheDestroyedViewportTransition() async throws {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 520, height: 320))
        let window = NSWindow(
            contentRect: webView.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        webView.loadHTMLString(
            "<body style='margin:0;height:4000px'><p>Document</p></body>",
            baseURL: nil
        )
        try await waitUntil {
            await (try? webView.evaluateJavaScript("document.readyState") as? String) == "complete"
        }

        let url = URL(fileURLWithPath: "/tmp/remembered-scroll.md")
        let memory = MarkdownDocumentViewportMemory()
        var leavingTransition: MarkdownDocumentViewportTransition? =
            MarkdownDocumentViewportTransition(memory: memory)
        _ = try await webView.evaluateJavaScript("window.scrollTo(0, 900)")
        leavingTransition?.capture(documentURL: url, in: webView)
        try await waitUntil { memory.offset(for: url) >= 899 }
        leavingTransition = nil

        _ = try await webView.evaluateJavaScript("window.scrollTo(0, 0)")
        let returningTransition = MarkdownDocumentViewportTransition(memory: memory)
        returningTransition.prepare(
            documentID: "return",
            arriving: url,
            leaving: nil,
            in: webView
        )
        returningTransition.acceptCommit(documentID: "return")
        try await waitUntil {
            let offset = try? await webView.evaluateJavaScript("window.scrollY") as? Double
            return (offset ?? 0) >= 899
        }
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(2),
        _ condition: @escaping @MainActor () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while await !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await condition())
    }
}
