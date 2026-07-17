import AppKit
import Foundation
@testable import Imagen
import WebKit

@MainActor
final class WebViewBenchmarkHost: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private let window: NSWindow
    private var shellContinuation: CheckedContinuation<Void, Error>?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.setURLSchemeHandler(
            DocumentRendererAssetSchemeHandler(),
            forURLScheme: DocumentRendererAssetSchemeHandler.scheme
        )

        let frame = CGRect(x: 0, y: 0, width: 900, height: 640)
        let webView = WKWebView(frame: frame, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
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
                baseURL: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            )
        }
    }

    func render(_ source: String, revision: Int) async throws -> DiagramRenderState {
        let payload = try Self.json([
            "version": MarkdownDocumentBridgeUpdate.protocolVersion,
            "revision": revision,
            "source": source,
            "editingProfile": MarkdownDocumentEditingProfile.markdown.bridgePayload,
        ])
        let script = """
        const bridge = window.ImagenDocumentBridge;
        if (!bridge || typeof bridge.update !== 'function') {
          throw new Error('ImagenDocumentBridge.update is unavailable');
        }
        const started = performance.now();
        const result = await bridge.update(\(payload));
        const elapsed = performance.now() - started;
        return JSON.stringify({ elapsed, result, inspect: bridge.inspect() });
        """
        let value = try await callAsync(script)
        return try DiagramRenderState(json: value)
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

    private func callAsync(_ script: String) async throws -> String {
        let value = try await webView.callAsyncJavaScript(
            script,
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        return value as? String ?? ""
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

    private static func json(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let value = String(data: data, encoding: .utf8) else {
            throw DiagramBenchmarkError.invalidJSON
        }
        return value
    }

    private var webProcessIdentifier: pid_t {
        (webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
    }
}

struct DiagramRenderState {
    let elapsedMilliseconds: Double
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
