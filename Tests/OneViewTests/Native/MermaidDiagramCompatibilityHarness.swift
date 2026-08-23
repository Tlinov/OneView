import AppKit
import Foundation
@testable import OneView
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
        try await navigationWaiter.load(webView, html: TextDocumentHTML.shell())
        let harness = MermaidCompatibilityHarness(
            window: window,
            webView: webView,
            navigationWaiter: navigationWaiter
        )
        try await harness.waitForRuntime()
        return harness
    }

    func close() {
        webView.navigationDelegate = nil
        window.orderOut(nil)
    }
}

extension MermaidCompatibilityHarness {
    func update(
        source: String,
        revision: Int,
        vocabulary: TextRendererVocabulary = .localized()
    ) async throws {
        let payload = try json([
            "version": TextDocumentBridge.protocolVersion,
            "revision": revision,
            "source": source,
            "presentationProfile": TextDocumentPresentationProfile.markdown.bridgePayload,
            "documentID": "mermaid-compatibility-\(revision)",
            "documentBaseURL": FileManager.default.temporaryDirectory.absoluteString,
            "resourceBaseURL": "oneview-document://mermaid-compatibility/",
            "isEditable": true,
            "vocabulary": vocabulary.bridgePayload,
        ])
        let script = """
        (() => {
          const bridge = window.OneViewDocumentBridge;
          const request = \(payload);
          window.__oneviewCompatibilityUpdate = (async () => {
            await bridge.prepareDocument(request);
            await bridge.installPreparedDocument(request.revision);
            return bridge.acknowledgeCommit(request.revision);
          })()
            .then((value) => { window.__oneviewCompatibilityUpdateResult = value; return value; })
            .catch((error) => { window.__oneviewCompatibilityUpdateError = String(error); throw error; });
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
        JSON.stringify(\(payload).map((source) => window.OneViewDocumentBridge.analyzeDiagram(source)))
        """)
        guard let data = value.data(using: .utf8),
              let array = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { throw MermaidCompatibilityHarnessError("Could not decode analyzer result") }
        return array.map(MermaidAnalysisState.init)
    }

    func evaluateJavaScript(_ script: String) async throws -> String {
        try await evaluateString(script)
    }

    func probeWorkerTimeout() async throws -> MermaidWorkerTimeoutState {
        let vocabulary = try json(TextRendererVocabulary.localized().bridgePayload)
        let value = try await callAsyncString("""
        const vocabulary = \(vocabulary);
        const probe = new window.MermaidDiagramRenderer({
          beautifulWorkerSource: 'globalThis.onmessage = () => {}',
          officialMermaidURL: 'oneview-renderer://assets/mermaid.min.js',
          workerTimeoutMS: 25
        });
        probe.beginRevision(999);
        const result = await probe.render('flowchart LR\\n A[Timeout] --> B[Fallback]', {
          revision: 999,
          index: 0,
          nonce: 'timeout-probe',
          vocabulary
        });
        return JSON.stringify({ engine: result.engine, worker: probe.inspect().worker });
        """)
        guard let data = value.data(using: .utf8),
              let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw MermaidCompatibilityHarnessError("Could not decode worker timeout result") }
        return MermaidWorkerTimeoutState(payload)
    }

    func probeWorkerRevisionSupersession() async throws -> MermaidWorkerSupersessionState {
        let vocabulary = try json(TextRendererVocabulary.localized().bridgePayload)
        let value = try await callAsyncString(
            Self.workerRevisionSupersessionScript(vocabulary: vocabulary)
        )
        guard let data = value.data(using: .utf8),
              let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw MermaidCompatibilityHarnessError("Could not decode worker supersession result") }
        return MermaidWorkerSupersessionState(payload)
    }

    func probeSVGSanitizer() async throws -> String {
        let vocabulary = try json(TextRendererVocabulary.localized().bridgePayload)
        return try await callAsyncString("""
        const vocabulary = \(vocabulary);
        const rawSVG = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 60">
          <style>@import url(https://evil.example/theme); .bad { fill:url(https://evil.example/paint) }</style>
          <script>globalThis.compromised = true</script>
          <defs><marker id="arrow"><path d="M0 0L6 3L0 6Z"/></marker><linearGradient id="paint"/></defs>
          <a href="https://evil.example/link"><rect width="20" height="20"/></a>
          <image href="https://evil.example/image.png" width="20" height="20"/>
          <path id="body" d="M0 30L100 30" marker-end="url(#arrow)" stroke="url(#paint)"
            fill="url(https://evil.example/fill)" style="filter:url(https://evil.example/filter)"/>
        </svg>`;
        const workerSource = `globalThis.onmessage = (event) => globalThis.postMessage({
          requestID: event.data.requestID,
          revision: event.data.revision,
          ok: true,
          svg: ${JSON.stringify(rawSVG)}
        })`;
        const probe = new window.MermaidDiagramRenderer({
          beautifulWorkerSource: workerSource,
          officialMermaidURL: 'oneview-renderer://assets/mermaid.min.js'
        });
        probe.beginRevision(777);
        const result = await probe.render('flowchart LR\\n A --> B', {
          revision: 777,
          index: 0,
          nonce: 'sanitizer-probe',
          vocabulary
        });
        return result.svg;
        """)
    }
}

private extension MermaidCompatibilityHarness {
    func waitForRuntime(timeout: Duration = .seconds(3)) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            let version = try? await evaluateString(
                "String(window.OneViewDocumentBridge?.version || 0)"
            )
            if version == String(TextDocumentBridge.protocolVersion) {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw MermaidCompatibilityHarnessError("Text document runtime did not become ready")
    }

    static func workerRevisionSupersessionScript(vocabulary: String) -> String {
        """
        const vocabulary = \(vocabulary);
        const workerSource = `globalThis.onmessage = (event) => {
          const request = event.data;
          if (request.revision === 1) { while (true) {} }
          globalThis.postMessage({
            requestID: request.requestID,
            revision: request.revision,
            ok: true,
            svg: '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 40"><text>Current revision</text></svg>'
          });
        }`;
        const timeoutMS = 1200;
        const probe = new window.MermaidDiagramRenderer({
          beautifulWorkerSource: workerSource,
          officialMermaidURL: 'oneview-renderer://assets/mermaid.min.js',
          workerTimeoutMS: timeoutMS
        });
        probe.beginRevision(1);
        const obsolete = probe.render('flowchart LR\\n A[Obsolete] --> B[Blocked]', {
          revision: 1,
          index: 0,
          nonce: 'obsolete-revision',
          vocabulary
        }).then(
          () => 'unexpected_success',
          (error) => error?.diagnostics?.[0]?.code || 'missing_diagnostic'
        );
        for (let attempt = 0; attempt < 50 && probe.inspect().worker.pending === 0; attempt += 1) {
          await new Promise((resolve) => setTimeout(resolve, 2));
        }
        await new Promise((resolve) => setTimeout(resolve, 20));
        const startedAt = performance.now();
        probe.beginRevision(2);
        const current = await probe.render('flowchart LR\\n A[Current] --> B[Ready]', {
          revision: 2,
          index: 0,
          nonce: 'current-revision',
          vocabulary
        });
        const elapsedMS = performance.now() - startedAt;
        const staleCode = await obsolete;
        const inspection = probe.inspect();
        return JSON.stringify({
          engine: current.engine,
          staleCode,
          elapsedMS,
          timeoutMS,
          officialBundleLoads: inspection.officialBundleLoads,
          worker: inspection.worker
        });
        """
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
      const bridge = window.OneViewDocumentBridge;
      const state = bridge.inspect();
      state.diagrams = state.diagrams.map((prepared, index) => {
        const host = document.querySelector(`.oneview-diagram[data-block-index="${index}"]`);
        const svgString = bridge.svgForBlock(index) || '';
        const svg = host?.shadowRoot?.querySelector('svg')
          || (svgString ? new DOMParser().parseFromString(svgString, 'image/svg+xml').documentElement : null);
        const title = svg ? [...svg.children].find((node) => node.localName === 'title') : null;
        const desc = svg ? [...svg.children].find((node) => node.localName === 'desc') : null;
        return {
          index,
          engine: prepared.engine || 'pending',
          hasShadowRoot: prepared.hasShadowRoot,
          svgPresent: svg !== null,
          ids: svg ? [...svg.querySelectorAll('[id]')].map((node) => node.id) : [],
          role: svg?.getAttribute('role') || null,
          ariaLabelledBy: svg?.getAttribute('aria-labelledby') || null,
          title: title?.textContent || '',
          desc: desc?.textContent || '',
          text: svg?.textContent || '',
          labels: svg ? [...svg.querySelectorAll('text,tspan,foreignObject span,foreignObject p')]
            .map((node) => node.textContent?.trim()).filter(Boolean) : [],
          svgString,
          cacheHit: host?.dataset.cacheHit || '',
          diagnosticCodes: prepared.diagnosticCodes || [],
        };
      });
      return state;
    })())
    """

    private static let snapshotScript = """
    JSON.stringify((() => {
      const bridge = window.OneViewDocumentBridge;
      const state = bridge.inspect();
      const mountPreparedSVG = (index) => {
        if (index < 0) return null;
        const svgString = bridge.svgForBlock(index);
        if (!svgString) return null;
        const host = document.createElement('div');
        host.style.cssText = 'position:fixed;left:-10000px;top:-10000px;pointer-events:none';
        const shadow = host.attachShadow({ mode: 'open' });
        shadow.innerHTML = svgString;
        document.body.append(host);
        return host;
      };
      const official = document.querySelector('.oneview-diagram[data-engine="official"]')
        || mountPreparedSVG(state.engines.indexOf('official'));
      const officialSVG = official?.shadowRoot?.querySelector('svg') || null;
      const officialText = officialSVG?.querySelector('text,tspan') || null;
      const officialShape = officialSVG?.querySelector(
        '.task,[fill]:not([fill="none"]):not([fill="transparent"])'
      ) || null;
      const beautiful = document.querySelector('.oneview-diagram[data-engine="beautiful"]')
        || mountPreparedSVG(state.engines.indexOf('beautiful'));
      const beautifulSVG = beautiful?.shadowRoot?.querySelector('svg') || null;
      const beautifulText = beautifulSVG?.querySelector('text,tspan') || null;
      const beautifulShape = beautifulSVG?.querySelector(
        '.node rect, .node polygon, .node circle, .node ellipse'
      ) || null;
      const snapshot = {
        commitCount: state.commitCount,
        renderCount: state.renderer.renderCount,
        cssPaper: getComputedStyle(document.documentElement).getPropertyValue('--paper').trim(),
        svgByBlock: state.diagrams.map((_, index) => bridge.svgForBlock(index) || ''),
        officialTextColor: officialText ? getComputedStyle(officialText).fill : '',
        officialShapeColor: officialShape ? getComputedStyle(officialShape).fill : '',
        beautifulTextColor: beautifulText ? getComputedStyle(beautifulText).fill : '',
        beautifulShapeColor: beautifulShape ? getComputedStyle(beautifulShape).fill : ''
      };
      if (official?.style.left === '-10000px') official.remove();
      if (beautiful?.style.left === '-10000px') beautiful.remove();
      return snapshot;
    })())
    """
}

@MainActor
private final class MermaidCompatibilityNavigationWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?

    func load(_ webView: WKWebView, html: String) async throws {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            webView.loadHTMLString(
                html,
                baseURL: URL(string: "oneview-renderer://assets/shell.html")
            )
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
