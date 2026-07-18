import AppKit
import Foundation
@testable import Imagen
import WebKit

@MainActor
final class WebViewBenchmarkHost: NSObject, WKNavigationDelegate {
    private let messageSink: BenchmarkScriptMessageSink
    private let webView: WKWebView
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
            name: MarkdownDocumentPreviewCoordinator.messageHandlerName
        )

        let frame = CGRect(x: 0, y: 0, width: 900, height: 640)
        let webView = WKWebView(frame: frame, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        self.messageSink = messageSink
        self.webView = webView
        window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()
        webView.navigationDelegate = self
        window.contentView = webView
        window.orderFrontRegardless()
    }

    func close() {
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: MarkdownDocumentPreviewCoordinator.messageHandlerName
        )
        shellContinuation = nil
        window.orderOut(nil)
    }

    var residentBytes: UInt64 {
        DiagramBenchmarkProcessMemory.currentProcessResidentBytes +
            DiagramBenchmarkProcessMemory.residentBytes(processID: webProcessIdentifier)
    }

    func loadShellAndRender(_ source: String, revision: Int) async throws -> Double {
        let started = DispatchTime.now().uptimeNanoseconds
        try await loadShell()
        let state = try await render(source, revision: revision)
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        return max(elapsed, state.elapsedMilliseconds)
    }

    func loadShell() async throws {
        let shell = try MarkdownDocumentHTML.shell()
        try await withCheckedThrowingContinuation { continuation in
            shellContinuation = continuation
            webView.loadHTMLString(
                shell,
                baseURL: URL(string: "imagen-renderer://shell/")
            )
        }
    }

    func render(_ source: String, revision: Int) async throws -> DiagramRenderState {
        let update = MarkdownDocumentBridgeUpdate(
            documentID: "benchmark-document",
            revision: revision,
            source: source,
            editingProfile: .markdown,
            documentBaseURL: URL(fileURLWithPath: "/tmp/"),
            resourceBaseURL: URL(string: "imagen-document://resource/benchmark-document/")!
        )
        let started = DispatchTime.now().uptimeNanoseconds
        _ = try await webView.callAsyncJavaScript(
            MarkdownDocumentBridgeUpdate.invocationScript,
            arguments: ["payload": update.bridgePayload],
            in: nil,
            contentWorld: .page
        )
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        var state = try await inspect()
        state.elapsedMilliseconds = elapsed
        return state
    }

    func inspect() async throws -> DiagramRenderState {
        let script = """
        JSON.stringify({
          elapsed: 0,
          result: null,
          inspect: window.ImagenDocumentBridge ? window.ImagenDocumentBridge.inspect() : null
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
        }
    }
}
