import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import SwiftUI
import Testing
import WebKit

struct ViewerMarkdownNavigationIntegrationTests {
    @MainActor
    @Test("Cross-folder updates keep one shell and resolve each document's local media")
    func crossFolderUpdateKeepsTheRendererShell() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-markdown-cross-folder-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try makeCrossFolderDocument(root: root, folder: "first", heading: "One")
        let second = try makeCrossFolderDocument(root: root, folder: "second", heading: "Two")
        let input = MarkdownPreviewInput(document: first)
        let rootView = MarkdownPreviewHarness(input: input)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 860, height: 620),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = NSHostingController(rootView: rootView)
        NativeTestApplication.order(window)
        defer { window.orderOut(nil) }
        let webView = try await waitForWebView(in: #require(window.contentView))
        let firstState = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "first cross-folder document"
        ) { $0.source == first.source && $0.engines == ["beautiful"] && !$0.pending }
        try await waitForLocalImage(in: webView)
        let firstDocumentID = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "window.OneViewDocumentBridge.inspect().documentID"
        )

        input.document = second
        let secondState = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "second cross-folder document"
        ) { $0.source == second.source && $0.engines == ["beautiful"] && !$0.pending }
        try await waitForLocalImage(in: webView)
        let imageSource = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "document.querySelector('.oneview-image-widget img')?.src || ''"
        )
        try await postStaleSourceChanged(
            in: webView,
            documentID: firstDocumentID,
            revision: secondState.committedRevision
        )

        let presentedWebView = try findWebView(in: #require(window.contentView))
        #expect(presentedWebView === webView)
        #expect(secondState.shellLoadCount == 1)
        #expect(secondState.workerGeneration == firstState.workerGeneration)
        #expect(secondState.commitCount == firstState.commitCount + 1)
        #expect(secondState.cacheHits > firstState.cacheHits)
        #expect(imageSource.hasPrefix("oneview-document://"))
        #expect(input.receivedSources.isEmpty)
    }

    @MainActor
    @Test("Markdown navigation reuses its renderer and resets the viewport")
    func sameFolderNavigationReusesWebView() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        let viewer = ViewerModel()
        viewer.open(fixture.firstURL)
        try await waitUntil("first Markdown document and its folder catalog") {
            viewer.currentTextDocumentURL == fixture.firstURL && viewer.catalog.count == 2
        }

        let (window, webView) = try await makeViewerWindow(for: viewer)
        defer { window.orderOut(nil) }

        let firstState = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "first Markdown document"
        ) {
            $0.source == fixture.firstSource && $0.engines == ["beautiful"]
        }
        #expect(firstState.shellLoadCount == 1)
        #expect(firstState.workerGeneration == 1)

        webView.setMagnification(1.6, centeredAt: CGPoint(x: 240, y: 180))
        #expect(abs(webView.magnification - 1.6) < 0.001)

        viewer.showNext()
        try await waitUntil("second Markdown document") {
            viewer.currentTextDocumentURL == fixture.secondURL
        }
        let secondState = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "second Markdown document in the existing renderer"
        ) {
            $0.source == fixture.secondSource && $0.engines == ["beautiful"]
        }
        try await waitUntil("the second document viewport reset") {
            abs(webView.magnification - 1) < 0.001
                && (webView as? TextDocumentWebView)?.isDocumentViewportSettled == true
        }

        let contentView = try #require(window.contentView)
        let presentedWebView = try #require(findWebView(in: contentView))
        #expect(presentedWebView === webView)
        #expect(abs(webView.magnification - 1) < 0.001)
        #expect(secondState.shellLoadCount == 1)
        #expect(secondState.workerGeneration == firstState.workerGeneration)
        #expect(secondState.commitCount == firstState.commitCount + 1)
        #expect(secondState.cacheHits > firstState.cacheHits)

        let heading = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "(document.querySelector('.oneview-heading-1')?.textContent || '').replace(/^#\\s*/, '').trim()"
        )
        #expect(heading == "Second document")
    }

    private func makeFixture() throws -> MarkdownNavigationFixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-markdown-navigation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let diagram = """
        ```mermaid
        flowchart LR
          Start --> Finish
        ```
        """
        let fixture = MarkdownNavigationFixture(
            directory: directory,
            firstSource: "# First document\n\n\(diagram)",
            secondSource: "# Second document\n\n\(diagram)"
        )
        try Data(fixture.firstSource.utf8).write(to: fixture.firstURL)
        try Data(fixture.secondSource.utf8).write(to: fixture.secondURL)
        return fixture
    }

    private func makeCrossFolderDocument(
        root: URL,
        folder: String,
        heading: String
    ) throws -> MarkdownPreviewDocument {
        let directory = root.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("document.md")
        let imageURL = directory.appendingPathComponent("pixel.png")
        let png = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try png.write(to: imageURL)
        let source = """
        # \(heading)

        ![Local pixel](pixel.png)

        ```mermaid
        flowchart LR
          Start --> Finish
        ```
        """
        try Data(source.utf8).write(to: url)
        return MarkdownPreviewDocument(source: source, url: url)
    }

    @MainActor
    private func waitForLocalImage(in webView: WKWebView) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while clock.now < deadline {
            let value = try await MermaidDiagramIntegrationHarness.evaluate(
                webView,
                "String(document.querySelector('.oneview-image-widget img')?.naturalWidth || 0)"
            )
            if value == "1" { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for a local Markdown image")
    }

    @MainActor
    private func postStaleSourceChanged(
        in webView: WKWebView,
        documentID: String,
        revision: Int
    ) async throws {
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            window.webkit.messageHandlers.oneviewDocument.postMessage({
              kind: 'sourceChanged',
              documentID: '\(documentID)',
              revision: \(revision),
              source: '# stale callback'
            });
            'posted'
            """
        )
        try await Task.sleep(for: .milliseconds(30))
    }

    @MainActor
    private func makeViewerWindow(for viewer: ViewerModel) async throws -> (NSWindow, WKWebView) {
        let rootView = ViewerScreen(
            viewer: viewer,
            controls: ViewerControls()
        )
        .environmentObject(viewer)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 860, height: 620),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = NSHostingController(rootView: rootView)
        NativeTestApplication.order(window)
        return try await (window, waitForWebView(in: #require(window.contentView)))
    }

    @MainActor
    private func waitForWebView(
        in view: NSView,
        timeout: Duration = .seconds(5)
    ) async throws -> WKWebView {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            view.layoutSubtreeIfNeeded()
            if let webView = findWebView(in: view) {
                return webView
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(findWebView(in: view))
    }

    @MainActor
    private func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(10),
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
    private func findWebView(in view: NSView) -> WKWebView? {
        if let webView = view as? WKWebView { return webView }
        return view.subviews.lazy.compactMap(findWebView).first
    }
}

@MainActor
private final class MarkdownPreviewInput: ObservableObject {
    @Published var document: MarkdownPreviewDocument
    private(set) var receivedSources: [String] = []

    init(document: MarkdownPreviewDocument) {
        self.document = document
    }

    func receive(_ source: String) -> Bool {
        receivedSources.append(source)
        return true
    }
}

private struct MarkdownPreviewDocument {
    let source: String
    let url: URL
}

private struct MarkdownPreviewHarness: View {
    @ObservedObject var input: MarkdownPreviewInput

    var body: some View {
        TextDocumentFixtureView(
            source: input.document.source,
            presentationProfile: .markdown,
            documentURL: input.document.url,
            isEditable: true,
            replaceSource: input.receive
        )
    }
}

private struct MarkdownNavigationFixture {
    let directory: URL
    let firstSource: String
    let secondSource: String

    var firstURL: URL {
        directory.appendingPathComponent("01.md")
    }

    var secondURL: URL {
        directory.appendingPathComponent("02.md")
    }
}

private extension ViewerModel {
    var currentTextDocumentURL: URL? {
        guard case let .presented(_, .text(presentation)) = state else { return nil }
        return presentation.document?.url
    }
}

private extension ViewerMarkdownNavigationIntegrationTests {
    @MainActor
    @Test("Rendered Markdown cannot submit forms or replace the renderer shell")
    func implicitWebNavigationIsBlocked() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-markdown-navigation-policy-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: url) }
        let source = """
        # Safe document

        <form action="https://example.invalid/collect" method="post">
          <input name="secret" value="value">
          <button type="submit">Submit</button>
        </form>
        """
        try Data(source.utf8).write(to: url)
        let input = MarkdownPreviewInput(document: MarkdownPreviewDocument(source: source, url: url))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 720, height: 520),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = NSHostingController(rootView: MarkdownPreviewHarness(input: input))
        NativeTestApplication.order(window)
        defer { window.orderOut(nil) }
        let webView = try await waitForWebView(in: #require(window.contentView))
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "navigation-policy document"
        ) { $0.source == source }
        let shellURL = webView.url

        let formCount = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(document.querySelectorAll('form').length)"
        )
        _ = try? await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "window.location.assign('https://example.invalid/navigation'); 'attempted'"
        )
        _ = try? await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "window.location.assign('oneview-renderer://assets/mermaid.min.js'); 'attempted'"
        )
        try await Task.sleep(for: .milliseconds(100))
        let state = try await MermaidDiagramIntegrationHarness.rendererState(webView)

        #expect(formCount == "0")
        #expect(webView.url == shellURL)
        #expect(state.source == source)
        #expect(!state.resourceURLs.contains(where: { $0.hasPrefix("http") }))
    }
}
