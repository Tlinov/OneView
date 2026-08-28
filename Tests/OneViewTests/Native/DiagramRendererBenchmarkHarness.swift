import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import WebKit

@MainActor
final class WebViewBenchmarkHost: NSObject, WKNavigationDelegate {
    private let messageSink: BenchmarkScriptMessageSink
    private let webView: TextDocumentWebView
    private let window: NSWindow
    private var shellContinuation: CheckedContinuation<Void, Error>?

    override init() {
        let messageSink = BenchmarkScriptMessageSink()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.setURLSchemeHandler(
            DocumentRendererAssetSchemeHandler(),
            forURLScheme: DocumentRendererAssetSchemeHandler.scheme
        )
        configuration.userContentController.add(
            messageSink,
            name: TextDocumentBridgeCoordinator.messageHandlerName
        )

        let frame = CGRect(x: 0, y: 0, width: 900, height: 640)
        let webView = TextDocumentWebView(frame: frame, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        self.messageSink = messageSink
        self.webView = webView
        let benchmarkWindow = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window = benchmarkWindow
        super.init()
        webView.navigationDelegate = self
        benchmarkWindow.contentView = webView
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1800, height: 1400),
            backingScale: 2
        )
        let windowSizer = ViewerPresentationGeometryController()
        windowSizer.fitTextDocument(
            window: benchmarkWindow,
            assetID: URL(fileURLWithPath: "/tmp/oneview-text-benchmark.md"),
            display: display,
            force: true
        )
        webView.windowScaler = TextDocumentWindowScaler(
            plan: { request in
                windowSizer.planTextDocumentScale(
                    window: benchmarkWindow,
                    magnification: request.magnification,
                    viewportAnchor: request.viewportAnchor,
                    screenAnchor: request.screenAnchor,
                    viewportInsets: request.viewportInsets,
                    display: display
                )
            },
            commit: { plan in
                windowSizer.commitTextDocumentScale(
                    window: benchmarkWindow,
                    plan: plan,
                    display: display
                )
            }
        )
        NativeEvidenceApplication.present(benchmarkWindow)
    }

    func close() {
        webView.stopLoading()
        webView.windowScaler = .inert
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: TextDocumentBridgeCoordinator.messageHandlerName
        )
        shellContinuation = nil
        window.orderOut(nil)
    }

    var residentBytes: UInt64 {
        DiagramBenchmarkProcessMemory.currentProcessResidentBytes +
            DiagramBenchmarkProcessMemory.residentBytes(processID: webProcessIdentifier)
    }

    func loadShellAndRender(_ source: String, revision: Int) async throws -> Double {
        try await loadShellAndUpdate(source, profile: .markdown, revision: revision)
    }

    func loadShellAndUpdate(
        _ source: String,
        profile: TextDocumentPresentationProfile,
        revision: Int
    ) async throws -> Double {
        let started = DispatchTime.now().uptimeNanoseconds
        try await loadShell()
        let state = try await update(source, profile: profile, revision: revision)
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        return max(elapsed, state.elapsedMilliseconds)
    }

    func loadShell() async throws {
        let shell = try TextDocumentHTML.shell()
        try await withCheckedThrowingContinuation { continuation in
            shellContinuation = continuation
            webView.loadHTMLString(
                shell,
                baseURL: URL(string: "oneview-renderer://assets/shell.html")
            )
        }
        try await waitForRuntimeBridge()
    }

    func render(_ source: String, revision: Int) async throws -> DiagramRenderState {
        try await update(source, profile: .markdown, revision: revision)
    }

    func update(
        _ source: String,
        profile: TextDocumentPresentationProfile,
        revision: Int
    ) async throws -> DiagramRenderState {
        let document = TextDocumentBridgeDocument(
            documentID: "benchmark-document",
            revision: revision,
            source: source,
            presentationProfile: profile,
            documentBaseURL: URL(fileURLWithPath: "/tmp/"),
            resourceBaseURL: URL(string: "oneview-document://resource/benchmark-document/")!,
            isEditable: true
        )
        let started = DispatchTime.now().uptimeNanoseconds
        for operation in ["prepareDocument", "installPreparedDocument", "acknowledgeCommit"] {
            _ = try await webView.callAsyncJavaScript(
                TextDocumentBridge.operationScript,
                arguments: [
                    "operation": operation,
                    "payload": document.bridgePayload,
                    "revision": revision,
                ],
                in: nil,
                contentWorld: .page
            )
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        var state = try await inspect()
        state.elapsedMilliseconds = elapsed
        return state
    }

    func setEditingEnabled(_ enabled: Bool) async throws {
        _ = try await evaluate(
            "String(window.OneViewDocumentBridge.setEditingEnabled(\(enabled)))"
        )
    }

    func insertText(_ text: String) async throws -> Double {
        let before = try await inspect().sourceLength
        _ = try await webView.callAsyncJavaScript(
            "window.OneViewDocumentBridge.revealSource(position); return 'focused';",
            arguments: ["position": before],
            in: nil,
            contentWorld: .page
        )
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(webView)
        let event = try requireEvent(text)
        let started = DispatchTime.now().uptimeNanoseconds
        webView.keyDown(with: event)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while clock.now < deadline {
            if try await inspect().sourceLength == before + text.utf16.count {
                return Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
            }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw DiagramBenchmarkError.inputDidNotCommit
    }

    func prepareViewportBenchmark() async throws {
        webView.prepareDocumentViewport()
        try await waitForViewport(after: -1, magnification: webView.magnification)
    }

    func zoomDocument(by factor: CGFloat) async throws -> Double {
        let before = await webView.captureViewport()?.appliedRevision ?? 0
        let expectedMagnification = webView.magnification * factor
        let started = DispatchTime.now().uptimeNanoseconds
        webView.zoomDocument(by: factor, viewportAnchor: CGPoint(x: 0.43, y: 0.47))
        try await waitForViewport(after: before, magnification: expectedMagnification)
        return Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
    }

    func inspect() async throws -> DiagramRenderState {
        let script = """
        JSON.stringify({
          elapsed: 0,
          result: null,
          inspect: window.OneViewDocumentBridge ? window.OneViewDocumentBridge.inspect() : null
        })
        """
        let value = try await evaluate(script)
        return try DiagramRenderState(json: value)
    }

    func webView(_: WKWebView, didFinish _: WKNavigation!) {
        shellContinuation?.resume()
        shellContinuation = nil
    }

    func webView(_: WKWebView, didFail _: WKNavigation!, withError error: Error) {
        shellContinuation?.resume(throwing: error)
        shellContinuation = nil
    }

    func webView(
        _: WKWebView,
        didFailProvisionalNavigation _: WKNavigation!,
        withError error: Error
    ) {
        shellContinuation?.resume(throwing: error)
        shellContinuation = nil
    }

    private func evaluate(_ script: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(script) { value, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: value as? String ?? "")
                }
            }
        }
    }

    private func waitForRuntimeBridge() async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while clock.now < deadline {
            if try await evaluate("String(typeof window.OneViewDocumentBridge)") == "object" {
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw DiagramBenchmarkError.runtimeDidNotBecomeReady
    }

    private func waitForViewport(after revision: Int, magnification: CGFloat) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while clock.now < deadline {
            let magnificationMatches = abs(webView.magnification - magnification) < 0.000_01
            if magnificationMatches, webView.isDocumentViewportSettled {
                if let viewport = await webView.captureViewport(), viewport.appliedRevision > revision {
                    return
                }
            }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw DiagramBenchmarkError.viewportDidNotCommit
    }

    private func requireEvent(_ text: String) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: text,
            charactersIgnoringModifiers: text,
            isARepeat: false,
            keyCode: 0
        ) else { throw DiagramBenchmarkError.keyEventCreationFailed }
        return event
    }

    private var webProcessIdentifier: pid_t {
        (webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
    }
}

struct DiagramRenderState {
    var elapsedMilliseconds: Double
    let engines: [String]
    let shellLoadCount: Int
    let officialBundleLoads: Int
    let resourceURLs: [String]
    let cacheEntries: Int
    let cacheHits: Int
    let cacheMisses: Int
    let sourceLength: Int
    let loadedLanguages: [String]

    init(json: String) throws {
        guard let data = json.data(using: .utf8),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let inspect = root["inspect"] as? [String: Any]
        else {
            throw DiagramBenchmarkError.invalidJSON
        }
        elapsedMilliseconds = root["elapsed"] as? Double ?? 0
        engines = inspect["engines"] as? [String] ?? []
        shellLoadCount = inspect["shellLoadCount"] as? Int ?? 0
        resourceURLs = inspect["resourceURLs"] as? [String] ?? []
        let renderer = inspect["renderer"] as? [String: Any] ?? [:]
        officialBundleLoads = renderer["officialBundleLoads"] as? Int ?? 0
        let cache = renderer["cache"] as? [String: Any] ?? [:]
        cacheEntries = cache["entries"] as? Int ?? 0
        cacheHits = cache["hits"] as? Int ?? 0
        cacheMisses = cache["misses"] as? Int ?? 0
        let editor = inspect["editor"] as? [String: Any] ?? [:]
        sourceLength = editor["sourceLength"] as? Int ?? 0
        let language = inspect["language"] as? [String: Any] ?? [:]
        loadedLanguages = language["loadedLanguages"] as? [String] ?? []
    }
}

@MainActor
private final class BenchmarkScriptMessageSink: NSObject, WKScriptMessageHandler {
    func userContentController(_: WKUserContentController, didReceive _: WKScriptMessage) {}
}

enum DiagramBenchmarkError: LocalizedError {
    case invalidJSON
    case invalidConfiguration(String)
    case invalidReceipt(String)
    case unexpectedEngine(lane: String, expected: String, actual: [String])
    case inputDidNotCommit
    case keyEventCreationFailed
    case runtimeDidNotBecomeReady
    case viewportDidNotCommit

    var errorDescription: String? {
        switch self {
        case .invalidJSON:
            "Could not decode the WKWebView diagram benchmark bridge payload."
        case let .invalidConfiguration(key):
            "Missing or invalid diagram benchmark configuration: \(key)."
        case let .invalidReceipt(engine):
            "Diagram benchmark receipt failed the \(engine) engine or local-resource contract."
        case let .unexpectedEngine(lane, expected, actual):
            "\(lane) expected \(expected), got \(actual)"
        case .inputDidNotCommit:
            "The CodeMirror input benchmark did not commit its real key event."
        case .keyEventCreationFailed:
            "Could not create the CodeMirror input benchmark key event."
        case .runtimeDidNotBecomeReady:
            "The versioned text runtime did not become ready before the benchmark timeout."
        case .viewportDidNotCommit:
            "The warm CodeMirror viewport transaction did not commit."
        }
    }
}
