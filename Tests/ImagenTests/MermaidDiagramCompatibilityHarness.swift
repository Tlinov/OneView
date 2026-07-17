import AppKit
import Foundation
@testable import Imagen
import Testing
import WebKit

@MainActor
final class MermaidCompatibilityHarness {
    let window: NSWindow
    let webView: WKWebView
    private let navigationWaiter: MermaidCompatibilityNavigationWaiter

    private init(
        window: NSWindow,
        webView: WKWebView,
        navigationWaiter: MermaidCompatibilityNavigationWaiter
    ) {
        self.window = window
        self.webView = webView
        self.navigationWaiter = navigationWaiter
    }

    static func loadShell() async throws -> MermaidCompatibilityHarness {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.setURLSchemeHandler(
            DocumentRendererAssetSchemeHandler(),
            forURLScheme: DocumentRendererAssetSchemeHandler.scheme
        )
        let frame = CGRect(x: 0, y: 0, width: 980, height: 760)
        let webView = WKWebView(frame: frame, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        let navigationWaiter = MermaidCompatibilityNavigationWaiter()
        webView.navigationDelegate = navigationWaiter
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        window.orderFrontRegardless()
        try await navigationWaiter.load(webView, html: MarkdownDocumentHTML.shell())
        return MermaidCompatibilityHarness(
            window: window,
            webView: webView,
            navigationWaiter: navigationWaiter
        )
    }

    func close() {
        webView.navigationDelegate = nil
        window.orderOut(nil)
    }

    func update(source: String, revision: Int) async throws {
        let payload = try json(["version": 1, "revision": revision, "source": source])
        let script = """
        (() => {
          window.__imagenCompatibilityUpdate = window.ImagenDocumentBridge
            .update(\(payload))
            .then((value) => { window.__imagenCompatibilityUpdateResult = value; return value; })
            .catch((error) => { window.__imagenCompatibilityUpdateError = String(error); throw error; });
          return 'started';
        })()
        """
        _ = try await evaluateString(script)
    }

    func waitForState(
        description: String,
        timeout: Duration = .seconds(6),
        predicate: (MermaidCompatibilityRendererState) -> Bool
    ) async throws -> MermaidCompatibilityRendererState {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        var last = MermaidCompatibilityRendererState([:])
        while clock.now < deadline {
            if let current = try? await state() {
                last = current
                if predicate(current) { return current }
            }
            try await Task.sleep(for: .milliseconds(35))
        }
        Issue.record("Timed out waiting for \(description). Last state: \(last)")
        return last
    }

    func state() async throws -> MermaidCompatibilityRendererState {
        try await MermaidCompatibilityRendererState(evaluateJSONObject(Self.inspectionScript))
    }

    func snapshot() async throws -> MermaidThemeSnapshot {
        try await MermaidThemeSnapshot(evaluateJSONObject(Self.snapshotScript))
    }

    func snapshotPNG() async throws -> Data {
        let image: NSImage = try await withCheckedThrowingContinuation { continuation in
            webView.takeSnapshot(with: nil) { image, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: MermaidCompatibilityHarnessError("WKWebView returned no snapshot"))
                }
            }
        }
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:])
        else { throw MermaidCompatibilityHarnessError("Could not encode WKWebView snapshot") }
        return png
    }

    func applyDarkTokenOverride() async throws {
        _ = try await evaluateString("""
        (() => {
          const style = document.documentElement.style;
          style.setProperty('--paper', 'rgb(18, 19, 22)');
          style.setProperty('--ink', 'rgb(244, 244, 241)');
          style.setProperty('--muted', 'rgb(181, 184, 190)');
          style.setProperty('--line', 'rgba(255,255,255,.16)');
          style.setProperty('--soft', 'rgba(255,255,255,.07)');
          style.setProperty('--accent', 'rgb(121, 189, 212)');
          return 'ok';
        })()
        """)
    }

    func analyzeSources(_ sources: [String]) async throws -> [MermaidAnalysisState] {
        let payload = try json(sources)
        let value = try await evaluateString("""
        JSON.stringify(\(payload).map((source) => window.ImagenDocumentBridge.analyzeDiagram(source)))
        """)
        guard let data = value.data(using: .utf8),
              let array = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { throw MermaidCompatibilityHarnessError("Could not decode analyzer result") }
        return array.map(MermaidAnalysisState.init)
    }

    func probeWorkerTimeout() async throws -> MermaidWorkerTimeoutState {
        let value = try await callAsyncString("""
        const probe = new window.MermaidDiagramRenderer({
          beautifulWorkerSource: 'globalThis.onmessage = () => {}',
          officialMermaidURL: 'imagen-renderer://assets/mermaid.min.js',
          workerTimeoutMS: 25
        });
        probe.beginRevision(999);
        const result = await probe.render('flowchart LR\\n A[Timeout] --> B[Fallback]', {
          revision: 999,
          index: 0,
          nonce: 'timeout-probe'
        });
        return JSON.stringify({ engine: result.engine, worker: probe.inspect().worker });
        """)
        guard let data = value.data(using: .utf8),
              let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw MermaidCompatibilityHarnessError("Could not decode worker timeout result") }
        return MermaidWorkerTimeoutState(payload)
    }

    private func evaluateJSONObject(_ script: String) async throws -> [String: Any] {
        let value = try await evaluateString(script)
        guard let data = value.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw MermaidCompatibilityHarnessError("Could not decode JSON object: \(value)") }
        return object
    }

    private func evaluateString(_ script: String) async throws -> String {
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

    private func callAsyncString(_ script: String) async throws -> String {
        let value = try await webView.callAsyncJavaScript(
            script,
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        return value as? String ?? ""
    }

    private func json(_ object: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let value = String(data: data, encoding: .utf8) else {
            throw MermaidCompatibilityHarnessError("Could not encode JSON")
        }
        return value
    }

    private static let inspectionScript = """
    JSON.stringify((() => {
      const state = window.ImagenDocumentBridge.inspect();
      const hosts = [...document.querySelectorAll('.imagen-diagram')];
      state.diagrams = hosts.map((host, index) => {
        const svg = host.shadowRoot?.querySelector('svg') || null;
        const title = svg ? [...svg.children].find((node) => node.localName === 'title') : null;
        const desc = svg ? [...svg.children].find((node) => node.localName === 'desc') : null;
        return {
          index,
          engine: host.dataset.engine || 'pending',
          hasShadowRoot: host.shadowRoot !== null,
          svgPresent: svg !== null,
          ids: svg ? [...svg.querySelectorAll('[id]')].map((node) => node.id) : [],
          role: svg?.getAttribute('role') || null,
          ariaLabelledBy: svg?.getAttribute('aria-labelledby') || null,
          title: title?.textContent || '',
          desc: desc?.textContent || '',
          text: svg?.textContent || '',
          svgString: window.ImagenDocumentBridge.svgForBlock(index) || '',
          cacheHit: host.dataset.cacheHit || '',
        };
      });
      return state;
    })())
    """

    private static let snapshotScript = """
    JSON.stringify((() => {
      const state = window.ImagenDocumentBridge.inspect();
      const hosts = [...document.querySelectorAll('.imagen-diagram')];
      const official = hosts.find((host) => host.dataset.engine === 'official');
      const officialSVG = official?.shadowRoot?.querySelector('svg') || null;
      const officialText = officialSVG?.querySelector('text,tspan') || null;
      const officialShape = officialSVG?.querySelector(
        '.task,[fill]:not([fill="none"]):not([fill="transparent"])'
      ) || null;
      const beautiful = hosts.find((host) => host.dataset.engine === 'beautiful');
      const beautifulSVG = beautiful?.shadowRoot?.querySelector('svg') || null;
      const beautifulText = beautifulSVG?.querySelector('text,tspan') || null;
      const beautifulShape = beautifulSVG?.querySelector(
        '.node rect, .node polygon, .node circle, .node ellipse'
      ) || null;
      return {
        commitCount: state.commitCount,
        renderCount: state.renderer.renderCount,
        cssPaper: getComputedStyle(document.documentElement).getPropertyValue('--paper').trim(),
        svgByBlock: state.diagrams.map((_, index) => window.ImagenDocumentBridge.svgForBlock(index) || ''),
        officialTextColor: officialText ? getComputedStyle(officialText).fill : '',
        officialShapeColor: officialShape ? getComputedStyle(officialShape).fill : '',
        beautifulTextColor: beautifulText ? getComputedStyle(beautifulText).fill : '',
        beautifulShapeColor: beautifulShape ? getComputedStyle(beautifulShape).fill : ''
      };
    })())
    """
}

@MainActor
private final class MermaidCompatibilityNavigationWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?

    func load(_ webView: WKWebView, html: String) async throws {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            webView.loadHTMLString(html, baseURL: FileManager.default.temporaryDirectory)
        }
    }

    func webView(_: WKWebView, didFinish _: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_: WKWebView, didFail _: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func webView(_: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}
