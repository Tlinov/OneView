import AppKit
import Foundation
@testable import Imagen
import Testing
import WebKit

@MainActor
@Suite(.serialized)
struct MarkdownReferenceNavigationTests {
    @Test("Ordinary reference clicks open their destination while Command-click edits")
    func referenceClicksHaveOneDeterministicMeaning() async throws {
        let fixture = try ReferenceNavigationFixture()
        defer { fixture.remove() }
        let recorder = ReferenceActionRecorder()
        let harness = ReferenceNavigationHarness(recorder: recorder)
        defer { harness.close() }
        try await harness.load(fixture)

        let hrefs = try await harness.referenceHrefs()
        #expect(hrefs.count == 4)
        #expect(hrefs[0] == "https://example.com/")
        #expect(hrefs[1] == "https://example.com/")
        #expect(hrefs[2] == fixture.linkedFile.absoluteString)
        #expect(hrefs[3].hasPrefix("imagen-reference://reveal?"))
        let expectedActions: [DocumentLinkAction] = try [
            .openExternal(#require(URL(string: "https://example.com/"))),
            .openExternal(#require(URL(string: "https://example.com/"))),
            .revealInFinder(fixture.linkedFile),
            .revealInFinder(fixture.linkedFile),
        ]

        for index in hrefs.indices {
            try await harness.activateReference(at: index)
            try await waitForActionCount(index + 1, recorder: recorder)
        }
        #expect(recorder.actions == expectedActions)

        let commandEditState = try await harness.commandEditFirstRenderedReference()
        #expect(commandEditState["source"] == "[Browser](https://example.com)")
        #expect(commandEditState["visible"]?.contains("Browser") == true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(recorder.actions == expectedActions)

        try await harness.activateFirstReferenceInsideLiveEditor()
        try await waitForActionCount(expectedActions.count + 1, recorder: recorder)
        #expect(try recorder.actions.last == .openExternal(#require(URL(string: "https://example.com/"))))

        let liveCommandEditState = try await harness.commandEditFirstReferenceInsideLiveEditor()
        #expect(liveCommandEditState["source"] == "[Browser](https://example.com)")
        #expect(liveCommandEditState["visible"]?.contains("https://example.com") == true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(recorder.actions.count == expectedActions.count + 1)

        try await harness.activateDefinedReferenceInsideLiveEditor()
        try await waitForActionCount(expectedActions.count + 2, recorder: recorder)
        #expect(try recorder.actions.last == .openExternal(#require(URL(string: "https://example.com/"))))
    }

    private func waitForActionCount(
        _ count: Int,
        recorder: ReferenceActionRecorder
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while clock.now < deadline {
            if recorder.actions.count == count { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for reference action \(count)")
    }
}

@MainActor
private final class ReferenceNavigationHarness {
    private let configuration: WKWebViewConfiguration
    private let coordinator: MarkdownDocumentPreviewCoordinator
    private let webView: WKWebView
    private let window: NSWindow

    init(recorder: ReferenceActionRecorder) {
        configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.setURLSchemeHandler(
            DocumentRendererAssetSchemeHandler(),
            forURLScheme: DocumentRendererAssetSchemeHandler.scheme
        )
        let navigator = DocumentReferenceNavigator { recorder.actions.append($0) }
        coordinator = MarkdownDocumentPreviewCoordinator(
            replaceSource: { _ in true },
            referenceNavigator: navigator
        )
        configuration.setURLSchemeHandler(
            coordinator.resourceSchemeHandler,
            forURLScheme: DocumentResourceSchemeHandler.scheme
        )
        configuration.userContentController.add(
            coordinator,
            name: MarkdownDocumentPreviewCoordinator.messageHandlerName
        )
        webView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 720, height: 480),
            configuration: configuration
        )
        webView.navigationDelegate = coordinator
        window = NSWindow(
            contentRect: webView.frame,
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        window.orderFrontRegardless()
    }

    func load(_ fixture: ReferenceNavigationFixture) async throws {
        coordinator.update(
            webView,
            source: fixture.source,
            editingProfile: .markdown,
            documentURL: fixture.document,
            isEditable: true
        )
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "document references"
        ) { $0.source == fixture.source }
    }

    func referenceHrefs() async throws -> [String] {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "JSON.stringify([...document.querySelectorAll('#document a')].map(link => link.href))"
        )
        let data = try #require(json.data(using: .utf8))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String])
    }

    func activateReference(at index: Int) async throws {
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "document.querySelectorAll('#document a')[\(index)].click(); 'clicked'"
        )
    }

    func commandEditFirstRenderedReference() async throws -> [String: String] {
        let json = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            const link = document.querySelector('#document a');
            const bounds = link.getBoundingClientRect();
            link.dispatchEvent(new PointerEvent('pointerdown', {
              bubbles: true,
              button: 0,
              metaKey: true,
              clientX: bounds.left + bounds.width / 2,
              clientY: bounds.top + bounds.height / 2
            }));
            link.dispatchEvent(new MouseEvent('click', { bubbles: true, metaKey: true }));
            for (let attempt = 0; attempt < 200 && !document.querySelector('.imagen-block-editor'); attempt += 1) {
              await new Promise(resolve => setTimeout(resolve, 5));
            }
            const editor = document.querySelector('.imagen-block-editor');
            if (!editor) throw new Error('Command-click did not begin Markdown editing');
            return JSON.stringify({ source: editor?.value || '', visible: editor?.textContent || '' });
            """
        )
        let data = try #require(json.data(using: .utf8))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: String])
    }

    func activateFirstReferenceInsideLiveEditor() async throws {
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            (() => {
              const reference = document.querySelector('.cm-content .imagen-live-link');
              const bounds = reference.getBoundingClientRect();
              reference.dispatchEvent(new PointerEvent('pointerdown', {
                bubbles: true,
                button: 0,
                clientX: bounds.left + bounds.width / 2,
                clientY: bounds.top + bounds.height / 2
              }));
              return 'clicked';
            })()
            """
        )
    }

    func commandEditFirstReferenceInsideLiveEditor() async throws -> [String: String] {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify((() => {
              const reference = document.querySelector('.cm-content .imagen-live-link');
              const bounds = reference.getBoundingClientRect();
              reference.dispatchEvent(new PointerEvent('pointerdown', {
                bubbles: true,
                button: 0,
                metaKey: true,
                clientX: bounds.left + bounds.width / 2,
                clientY: bounds.top + bounds.height / 2
              }));
              const editor = document.querySelector('.imagen-block-editor');
              return { source: editor?.value || '', visible: editor?.textContent || '' };
            })())
            """
        )
        let data = try #require(json.data(using: .utf8))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: String])
    }

    func activateDefinedReferenceInsideLiveEditor() async throws {
        _ = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            await window.ImagenDocumentBridge.beginEditing(1, 0);
            const reference = document.querySelector('.cm-content .imagen-live-link');
            const bounds = reference.getBoundingClientRect();
            reference.dispatchEvent(new PointerEvent('pointerdown', {
              bubbles: true,
              button: 0,
              clientX: bounds.left + bounds.width / 2,
              clientY: bounds.top + bounds.height / 2
            }));
            return 'clicked';
            """
        )
    }

    func close() {
        window.orderOut(nil)
        webView.navigationDelegate = nil
        configuration.userContentController.removeScriptMessageHandler(
            forName: MarkdownDocumentPreviewCoordinator.messageHandlerName
        )
        coordinator.releaseDocumentResources()
    }
}

@MainActor
private final class ReferenceActionRecorder {
    var actions: [DocumentLinkAction] = []
}

private final class ReferenceNavigationFixture {
    let root: URL
    let document: URL
    let linkedFile: URL

    var source: String {
        """
        [Browser](https://example.com)

        [Defined browser][browser]

        [File](linked.md)

        \(linkedFile.path)

        [browser]: https://example.com
        """
    }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-reference-navigation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        document = root.appendingPathComponent("document.md")
        linkedFile = root.appendingPathComponent("linked.md")
        try "# Document".write(to: document, atomically: true, encoding: .utf8)
        try "# Linked".write(to: linkedFile, atomically: true, encoding: .utf8)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
