import AppKit
import Foundation
@testable import OneView
import SwiftUI
import Testing
import WebKit

@MainActor
struct TextPresentationStagingTests {
    @Test func pendingTextWaitsForItsExactFrameAndCommitsTheMountedWebView() async throws {
        let fixture = try TextPresentationFixture()
        defer { fixture.remove() }
        let proof = TextFirstFrameProofGate()
        let surface = TextDocumentPresentationSurface(
            firstFrameProof: { webView in
                try await proof.waitForRelease(of: webView)
            }
        )
        let loaded = try await TextDocumentLoader.loadDocument(fixture.url)
        let document = EditableTextDocument(
            url: fixture.url,
            format: loaded.format,
            source: loaded.source,
            fileSnapshot: loaded.fileSnapshot,
            presentationSurface: surface
        )
        let host = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 720, height: 520)
        )
        let window = NSWindow(
            contentRect: host.bounds,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            surface.invalidate()
            window.orderOut(nil)
        }

        host.mount(.text(document))
        let firstPreparation = Task { try await surface.prepare(document) }
        await proof.waitUntilRequested()
        let coalescedPreparation = Task { try await surface.prepare(document) }

        #expect(!surface.hasPrepared(document))
        #expect(host.subviews.count == 1)
        #expect(host.subviews.first === surface.canvasView)
        #expect(proof.requestedWebView === surface.canvasView)

        proof.release()
        try await firstPreparation.value
        try await coalescedPreparation.value

        #expect(surface.hasPrepared(document))
        #expect(host.subviews.first === surface.canvasView)
        #expect(proof.requestCount == 1)
    }

    @Test func textPresentationLifecycleIdentityIsItsOneNativeSurface() {
        let sharedSurface = TextDocumentPresentationSurface()
        let otherSurface = TextDocumentPresentationSurface()
        let first = makeDocument(name: "first.md", surface: sharedSurface)
        let second = makeDocument(name: "second.txt", surface: sharedSurface)
        let other = makeDocument(name: "other.md", surface: otherSurface)
        defer {
            sharedSurface.invalidate()
            otherSurface.invalidate()
        }

        #expect(
            PreparedPresentation.text(first).sharesLifecycleOwner(
                with: .text(second)
            )
        )
        #expect(
            !PreparedPresentation.text(first).sharesLifecycleOwner(
                with: .text(other)
            )
        )
    }

    @Test func reloadingTheSameTextURLReplacesTheStateInTheSameEditor() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-text-reload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("document.md")
        try Data("# Before reload".utf8).write(to: url)
        let viewer = ViewerModel()
        let window = makeWindow(viewer: viewer)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        viewer.open(url)
        try await waitUntil("the first text session") {
            viewer.currentTextDocument?.url == url
        }
        let firstDocument = try #require(viewer.currentTextDocument)
        let webView = try await waitForWebView(in: #require(window.contentView))
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "the first source"
        ) { $0.source == "# Before reload" && !$0.pending }

        try Data("# After reload".utf8).write(to: url, options: .atomic)
        viewer.open(url)

        try await waitUntil("the replacement text session") {
            guard let document = viewer.currentTextDocument else { return false }
            return document !== firstDocument && document.source == "# After reload"
        }
        let replacement = try #require(viewer.currentTextDocument)
        #expect(replacement.presentationSurface === firstDocument.presentationSurface)
        let visible = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "the reloaded source"
        ) { $0.source == "# After reload" && !$0.pending }
        #expect(visible.source == "# After reload")
        let contentView = try #require(window.contentView)
        #expect(findWebView(in: contentView) === webView)
        let editorCount = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(document.querySelectorAll('.cm-editor').length)"
        )
        #expect(editorCount == "1")
    }

    private func makeDocument(
        name: String,
        surface: TextDocumentPresentationSurface
    ) -> EditableTextDocument {
        EditableTextDocument(
            url: FileManager.default.temporaryDirectory.appendingPathComponent(name),
            format: name.hasSuffix(".txt") ? .source(.plain) : .markdown,
            source: name,
            presentationSurface: surface
        )
    }

    private func makeWindow(viewer: ViewerModel) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 720, height: 520),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = NSHostingController(
            rootView: ViewerScreen(
                viewer: viewer,
                controls: ViewerControls()
            )
            .environmentObject(viewer)
        )
        return window
    }

    private func waitForWebView(in root: NSView) async throws -> WKWebView {
        try await waitUntil("the mounted text surface") {
            root.layoutSubtreeIfNeeded()
            return findWebView(in: root) != nil
        }
        return try #require(findWebView(in: root))
    }

    private func findWebView(in view: NSView) -> WKWebView? {
        if let webView = view as? WKWebView { return webView }
        return view.subviews.lazy.compactMap(findWebView).first
    }

    private func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(4),
        condition: () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for \(description)")
    }
}

@MainActor
private final class TextFirstFrameProofGate {
    private(set) var requestedWebView: TextDocumentWebView?
    private(set) var requestCount = 0
    private var requestWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var isReleased = false

    func waitForRelease(of webView: TextDocumentWebView) async throws {
        requestedWebView = webView
        requestCount += 1
        requestWaiters.forEach { $0.resume() }
        requestWaiters.removeAll()
        guard !isReleased else { return }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
        try Task.checkCancellation()
    }

    func waitUntilRequested() async {
        if requestedWebView != nil { return }
        await withCheckedContinuation { continuation in
            requestWaiters.append(continuation)
        }
    }

    func release() {
        isReleased = true
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters.removeAll()
    }
}

private final class TextPresentationFixture {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-text-staging-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("exact.md")
        try Data("# Exact staged document".utf8).write(to: url)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}
