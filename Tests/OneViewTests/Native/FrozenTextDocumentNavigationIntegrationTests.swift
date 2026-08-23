import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import SwiftUI
import Testing
import WebKit

@MainActor
struct FrozenTextNavigationTests {
    @Test("The one WebKit editor freezes its outgoing text document")
    func editorFreezesAcrossAtomicNavigation() async throws {
        for fileExtension in ["txt", "md"] {
            try await proveFrozenNavigation(fileExtension: fileExtension)
        }
    }

    private func proveFrozenNavigation(fileExtension: String) async throws {
        let fixture = try FrozenTextNavigationFixture(fileExtension: fileExtension)
        defer { fixture.remove() }
        let loader = GatedTextDocumentLoader(blockedURL: fixture.secondURL)
        let context = try await makePreparedContext(fixture: fixture, loader: loader)
        let viewer = context.viewer
        let presentation = context.presentation
        let firstDocument = context.document
        let window = context.window
        let webView = context.webView
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }

        viewer.showNext()
        try await waitUntil("outgoing editor freeze") {
            let isBlocked = await loader.isBlocked
            let editorIsFrozen = await editorIsFrozen(in: webView)
            return !presentation.acceptsUserEdits && isBlocked && editorIsFrozen
        }
        let rejectedInput = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            const content = document.querySelector('.cm-content');
            content.focus();
            document.execCommand('insertText', false, 'x');
            return window.OneViewDocumentBridge.inspect().source;
            """
        )
        #expect(rejectedInput == fixture.firstSource)
        #expect(firstDocument.source == fixture.firstSource)
        #expect(try String(contentsOf: fixture.firstURL, encoding: .utf8) == fixture.firstSource)

        await loader.release()
        try await waitUntil("incoming text document") {
            viewer.currentFrozenTextDocument?.url == fixture.secondURL
        }
        let incoming = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "incoming editor state"
        ) { $0.source == fixture.secondSource && !$0.pending }
        #expect(incoming.source == fixture.secondSource)
        let editorCount = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(document.querySelectorAll('.cm-editor').length)"
        )
        #expect(editorCount == "1")
    }

    private func makePreparedContext(
        fixture: FrozenTextNavigationFixture,
        loader: GatedTextDocumentLoader
    ) async throws -> FrozenTextNavigationContext {
        let viewer = ViewerModel(
            sourceRepository: PresentationSourceRepository(textDocumentLoader: loader.load)
        )
        let bridgeTrace = FrozenTextBridgeTrace()
        let presentation = TextPresentationController(
            frameProbe: WebKitFrameProbe(asyncJavaScriptStarter: bridgeTrace.start),
            firstFrameProof: { _ in }
        )
        let document = fixture.makeFirstDocument()
        viewer.open([fixture.firstURL, fixture.secondURL])
        viewer.loadingTask?.cancel()
        viewer.operationEpoch &+= 1
        viewer.publishPendingAsset(nil)
        viewer.publishPendingCandidate(nil)
        let window = makePreparationWindow(presentation: presentation)
        window.orderFrontRegardless()
        do {
            try await presentation.prepareReplacement(document)
        } catch {
            throw FrozenTextSetupFailure(
                phase: "initial preparation",
                underlying: error,
                bridgeEvents: bridgeTrace.events
            )
        }
        do {
            try await presentation.commitPreparedReplacement(document)
        } catch {
            throw FrozenTextSetupFailure(
                phase: "initial commit",
                underlying: error,
                bridgeEvents: bridgeTrace.events
            )
        }
        viewer.publishState(.presented(ImageAsset(url: fixture.firstURL), .text(presentation)))
        mountViewer(viewer, in: window)
        await Task.yield()
        let webView = try await waitForWebView(in: #require(window.contentView))
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "first editable text document"
        ) { $0.source == fixture.firstSource }
        return FrozenTextNavigationContext(
            viewer: viewer,
            presentation: presentation,
            document: document,
            window: window,
            webView: webView
        )
    }

    private func editorIsFrozen(in webView: WKWebView) async -> Bool {
        let value = try? await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(window.OneViewDocumentBridge.inspect().editor.editable)"
        )
        return value == "false"
    }

    private func makePreparationWindow(
        presentation: TextPresentationController
    ) -> NSWindow {
        let frame = CGRect(x: 0, y: 0, width: 720, height: 480)
        let host = PresentationPreparationHostView(frame: frame)
        host.mount(.text(presentation))
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        return window
    }

    private func mountViewer(_ viewer: ViewerModel, in window: NSWindow) {
        window.contentViewController = NSHostingController(
            rootView: ViewerScreen(
                viewer: viewer,
                controls: ViewerControls()
            )
            .environmentObject(viewer)
        )
    }

    private func waitForWebView(in root: NSView) async throws -> WKWebView {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while clock.now < deadline {
            root.layoutSubtreeIfNeeded()
            if let view = findWebView(in: root) { return view }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(findWebView(in: root))
    }

    private func findWebView(in view: NSView) -> WKWebView? {
        if let webView = view as? WKWebView { return webView }
        return view.subviews.lazy.compactMap(findWebView).first
    }

    private func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(12),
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

private struct FrozenTextSetupFailure: Error, CustomStringConvertible {
    let phase: String
    let underlying: Error
    let bridgeEvents: [String]

    var description: String {
        "Frozen text \(phase) failed after \(bridgeEvents): \(underlying)"
    }
}

@MainActor
private final class FrozenTextBridgeTrace {
    private(set) var events: [String] = []

    func start(
        _ webView: WKWebView,
        _ script: String,
        _ arguments: [String: Any],
        _ completion: @escaping WebKitFrameProbe.JavaScriptCompletion
    ) {
        let operation = arguments["operation"] as? String ?? "frameReceipt"
        events.append("\(operation):started")
        webView.callAsyncJavaScript(
            script,
            arguments: arguments,
            in: nil,
            in: .page
        ) { [weak self] result in
            self?.events.append("\(operation):\(Self.describe(result))")
            completion(result.map(Optional.some))
        }
    }

    private static func describe(_ result: Result<Any, Error>) -> String {
        switch result {
        case let .failure(error):
            return "failed(\(error))"
        case let .success(value):
            guard let envelope = value as? [String: Any] else {
                return "invalidResponse"
            }
            if envelope["ok"] as? Bool == true {
                let payload = envelope["result"] as? [String: Any]
                return payload?["status"] as? String ?? "invalidResponse"
            }
            if let code = envelope["errorCode"] as? String {
                return "bridgeError(\(code))"
            }
            return "invalidResponse"
        }
    }
}

private struct FrozenTextNavigationContext {
    let viewer: ViewerModel
    let presentation: TextPresentationController
    let document: EditableTextDocument
    let window: NSWindow
    let webView: WKWebView
}

private actor GatedTextDocumentLoader {
    private let blockedURL: URL
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var isBlocked = false

    init(blockedURL: URL) {
        self.blockedURL = blockedURL
    }

    func load(_ url: URL) async throws -> TextDocumentLoader.LoadedDocument {
        if url.standardizedFileURL == blockedURL.standardizedFileURL {
            await withCheckedContinuation { continuation in
                isBlocked = true
                self.continuation = continuation
            }
        }
        return try await TextDocumentLoader.loadDocument(url)
    }

    func release() {
        continuation?.resume()
        continuation = nil
        isBlocked = false
    }
}

private final class FrozenTextNavigationFixture {
    let directory: URL
    let firstSource: String
    let secondSource: String
    let firstURL: URL
    let secondURL: URL

    init(fileExtension: String) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-frozen-text-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        firstSource = fileExtension == "md" ? "# First document" : "First document"
        secondSource = fileExtension == "md" ? "# Second document" : "Second document"
        firstURL = directory.appendingPathComponent("01.\(fileExtension)")
        secondURL = directory.appendingPathComponent("02.\(fileExtension)")
        try Data(firstSource.utf8).write(to: firstURL)
        try Data(secondSource.utf8).write(to: secondURL)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    @MainActor
    func makeFirstDocument() -> EditableTextDocument {
        let format: TextDocumentFormat = firstURL.pathExtension == "md"
            ? .markdown
            : .source(.plain)
        return EditableTextDocument(
            url: firstURL,
            format: format,
            source: firstSource
        )
    }
}

private extension ViewerModel {
    var currentFrozenTextPresentation: TextPresentationController? {
        guard case let .presented(_, .text(presentation)) = state else { return nil }
        return presentation
    }

    var currentFrozenTextDocument: EditableTextDocument? {
        currentFrozenTextPresentation?.document
    }
}
