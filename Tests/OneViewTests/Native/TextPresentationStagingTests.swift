import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import SwiftUI
import Testing
import WebKit

@MainActor
struct TextPresentationStagingTests {
    @Test func pendingTextWaitsForItsExactFrameAndCommitsTheMountedWebView() async throws {
        let fixture = try TextPresentationFixture()
        defer { fixture.remove() }
        let proof = TextFirstFrameProofGate()
        let presentation = TextPresentationController(
            firstFrameProof: { webView in
                try await proof.waitForRelease(of: webView)
            }
        )
        let document = try await fixture.loadDocument()
        let host = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 720, height: 520)
        )
        let window = makeWindow(contentView: host)
        window.orderFrontRegardless()
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }

        host.mount(.text(presentation))
        let preparation = Task { try await presentation.prepareReplacement(document) }
        do {
            try await proof.waitUntilRequested()
        } catch {
            let result = await preparation.result
            Issue.record("Text preparation ended before exact-frame proof: \(result)")
            throw error
        }

        #expect(presentation.document == nil)
        #expect(!presentation.hasPrepared(document))
        #expect(host.subviews.count == 1)
        #expect(host.subviews.first === presentation.canvasView)
        #expect(proof.requestedWebView === presentation.surface.renderingView)

        proof.release()
        try await preparation.value
        #expect(presentation.hasPrepared(document))
        #expect(presentation.surface.hasTransitionCover == false)

        try await presentation.commitPreparedReplacement(document)
        #expect(presentation.document === document)
        #expect(host.subviews.first === presentation.canvasView)
        #expect(proof.requestCount == 1)
    }

    @Test func textPresentationLifecycleIdentityIsItsController() {
        let shared = TextPresentationController()
        let other = TextPresentationController()
        defer {
            shared.invalidate()
            other.invalidate()
        }

        #expect(
            PreparedPresentation.text(shared).sharesLifecycleOwner(
                with: .text(shared)
            )
        )
        #expect(
            !PreparedPresentation.text(shared).sharesLifecycleOwner(
                with: .text(other)
            )
        )
    }

    @Test func cancelledCandidateHandoffRestoresItsPreviousExactOwner() async {
        var visibleIdentity = "B"
        var hasCover = true
        var retainedCandidate: String? = "B"

        await #expect(throws: CancellationError.self) {
            try await TextCandidateOwnershipHandoff.reject(
                "B",
                because: CancellationError(),
                rollback: { candidate in
                    #expect(candidate == retainedCandidate)
                    visibleIdentity = "A"
                    hasCover = false
                    retainedCandidate = nil
                }
            )
        }

        #expect(visibleIdentity == "A")
        #expect(!hasCover)
        #expect(retainedCandidate == nil)
    }

    @Test func cancelledMiddleReplacementNeverBecomesTheVisibleDocument() async throws {
        let proof = TextSequencedProof()
        let presentation = TextPresentationController(
            readinessPolicy: TextPresentationReadinessPolicy(
                preparationTimeout: .seconds(15),
                firstExactFrameTimeout: .seconds(10),
                rollbackTimeout: .seconds(3)
            ),
            firstFrameProof: { webView in try await proof.prove(webView) }
        )
        let window = mount(presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        let first = makeDocument(name: "A.md", source: "# A")
        let middle = makeDocument(name: "B.md", source: "# B")
        let latest = makeDocument(name: "C.md", source: "# C")

        try await presentation.prepareReplacement(first)
        try await presentation.commitPreparedReplacement(first)
        let middleTask = Task { try await presentation.prepareReplacement(middle) }
        await proof.waitUntilSecondProofBegins()
        #expect(presentation.document === first)

        let latestTask = Task { try await presentation.prepareReplacement(latest) }
        do {
            try await middleTask.value
            Issue.record("The superseded middle document unexpectedly prepared")
        } catch is CancellationError {
            // The controller, rather than ViewerModel, owns this supersession.
        }
        try await latestTask.value

        #expect(presentation.document === first)
        #expect(presentation.hasPrepared(latest))
        #expect(presentation.surface.hasTransitionCover)
        try await presentation.commitPreparedReplacement(latest)

        let state = try await MermaidDiagramIntegrationHarness.waitForState(
            presentation.surface.renderingView,
            description: "the latest committed document"
        ) { $0.source == "# C" && !$0.pending && $0.installedDocumentID.isEmpty }
        #expect(presentation.document === latest)
        #expect(state.source == "# C")
        #expect(proof.seenSources == ["# A", "# B", "# C"])
        #expect(findWebViews(in: presentation.canvasView).count == 1)
        #expect(state.editorCount == 1)
    }

    @Test func failedReplacementRestoresThePreviousExactEditorState() async throws {
        let proof = TextFailingSecondProof()
        let presentation = TextPresentationController(
            readinessPolicy: TextPresentationReadinessPolicy(
                preparationTimeout: .seconds(8),
                firstExactFrameTimeout: .seconds(2),
                rollbackTimeout: .seconds(2)
            ),
            firstFrameProof: { webView in try await proof.prove(webView) }
        )
        let window = mount(presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        let first = makeDocument(name: "rollback-A.md", source: "# Exact A")
        let rejected = makeDocument(name: "rollback-B.md", source: "# Rejected B")

        try await presentation.prepareReplacement(first)
        try await presentation.commitPreparedReplacement(first)
        do {
            try await presentation.prepareReplacement(rejected)
            Issue.record("A replacement with no exact frame unexpectedly prepared")
        } catch PresentationPreparationError.renderingFailed {
            // The installed B state was rolled back under the exact A cover.
        }

        let state = try await MermaidDiagramIntegrationHarness.waitForState(
            presentation.surface.renderingView,
            description: "the rolled-back exact document"
        ) { $0.source == "# Exact A" && !$0.pending }
        #expect(presentation.document === first)
        #expect(state.preparedDocumentID.isEmpty)
        #expect(state.installedDocumentID.isEmpty)
        #expect(!presentation.surface.hasTransitionCover)
    }

    @Test func reloadingTheSameTextURLReplacesStateInsideOneController() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-text-reload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("document.md")
        try Data("# Before reload".utf8).write(to: url)
        let viewer = ViewerModel()
        let window = makeViewerWindow(viewer: viewer)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        viewer.open(url)
        try await waitUntil("the first text session") {
            viewer.currentTextDocument?.url == url
        }
        let firstDocument = try #require(viewer.currentTextDocument)
        let presentation = try #require(viewer.currentTextPresentation)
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
        #expect(viewer.currentTextPresentation === presentation)
        #expect(replacement !== firstDocument)
        let visible = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "the reloaded source"
        ) { $0.source == "# After reload" && !$0.pending }
        #expect(visible.source == "# After reload")
        let contentView = try #require(window.contentView)
        #expect(findWebView(in: contentView) === webView)
        #expect(visible.editorCount == 1)
    }

    private func makeDocument(name: String, source: String) -> EditableTextDocument {
        EditableTextDocument(
            url: FileManager.default.temporaryDirectory.appendingPathComponent(name),
            format: .markdown,
            source: source,
            writer: { _, _ in }
        )
    }

    private func mount(_ presentation: TextPresentationController) -> NSWindow {
        let host = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 720, height: 520)
        )
        host.mount(.text(presentation))
        let window = makeWindow(contentView: host)
        window.orderFrontRegardless()
        return window
    }

    private func makeWindow(contentView: NSView) -> NSWindow {
        let window = NSWindow(
            contentRect: contentView.bounds,
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = contentView
        return window
    }

    private func makeViewerWindow(viewer: ViewerModel) -> NSWindow {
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

    private func findWebViews(in view: NSView) -> [WKWebView] {
        (view as? WKWebView).map { [$0] } ?? view.subviews.flatMap(findWebViews)
    }

    private func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(5),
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
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var isReleased = false

    func waitForRelease(of webView: TextDocumentWebView) async throws {
        requestedWebView = webView
        requestCount += 1
        guard !isReleased else { return }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
        try Task.checkCancellation()
    }

    func waitUntilRequested() async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while requestedWebView == nil, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        _ = try #require(requestedWebView)
    }

    func release() {
        isReleased = true
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters.removeAll()
    }
}

@MainActor
private final class TextSequencedProof {
    private(set) var seenSources: [String] = []
    private var secondProofBegan = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func prove(_ webView: TextDocumentWebView) async throws {
        let source = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "window.OneViewDocumentBridge.inspect().source"
        )
        seenSources.append(source)
        guard seenSources.count == 2 else { return }
        secondProofBegan = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
        while true {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func waitUntilSecondProofBegins() async {
        if secondProofBegan { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}

@MainActor
private final class TextFailingSecondProof {
    private var callCount = 0

    func prove(_: TextDocumentWebView) async throws {
        callCount += 1
        if callCount == 2 { throw PresentationPreparationError.renderingFailed }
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

    @MainActor
    func loadDocument() async throws -> EditableTextDocument {
        let loaded = try await TextDocumentLoader.loadDocument(url)
        return EditableTextDocument(
            url: url,
            format: loaded.format,
            source: loaded.source,
            fileSnapshot: loaded.fileSnapshot
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}
