import AppKit
import Foundation
@testable import OneView
import SwiftUI
import Testing
import WebKit

enum MermaidDiagramIntegrationHarness {
    private static let rendererTestReadinessPolicy = TextPresentationReadinessPolicy(
        preparationTimeout: .seconds(40),
        firstExactFrameTimeout: .seconds(20),
        rollbackTimeout: .seconds(5)
    )

    @MainActor
    static func hostedWindow(
        for document: EditableTextDocument,
        viewMode: TextDocumentViewMode = .automatic
    ) async throws -> (NSWindow, WKWebView) {
        let presentation = TextPresentationController(
            readinessPolicy: rendererTestReadinessPolicy
        )
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 860, height: 620),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        presentation.canvasView.frame = window.contentLayoutRect
        window.contentView = presentation.canvasView
        // The editor's frame callbacks need AppKit to drive WebKit even when
        // the suite runs without any interactive test starting the event loop.
        NativeTestApplication.present(window)
        try await presentation.prepareReplacement(document, viewMode: viewMode)
        try await presentation.commitPreparedReplacement(document)
        let controller = NSHostingController(
            rootView: TextDocumentCanvas(presentation: presentation)
        )
        window.contentViewController = controller
        await Task.yield()
        window.contentView?.layoutSubtreeIfNeeded()
        return try (window, #require(findWebView(in: controller.view)))
    }

    @MainActor
    static func waitForState(
        _ webView: WKWebView,
        description: String,
        timeout: Duration = .seconds(45),
        requiresNativeCommit: Bool = true,
        predicate: (MermaidIntegrationState) -> Bool
    ) async throws -> MermaidIntegrationState {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        var last = MermaidIntegrationState.empty
        while clock.now < deadline {
            if let current = try? await rendererState(webView) {
                last = current
                let nativeCommitMatches = hasMatchingNativeCommit(
                    current,
                    in: webView,
                    required: requiresNativeCommit
                )
                if nativeCommitMatches, predicate(current) { return current }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for \(description). Last state: \(last)")
        return last
    }

    @MainActor
    private static func hasMatchingNativeCommit(
        _ state: MermaidIntegrationState,
        in webView: WKWebView,
        required: Bool
    ) -> Bool {
        guard required, let textWebView = webView as? TextDocumentWebView else { return true }
        return textWebView.represents(documentID: state.visibleDocumentID)
            && textWebView.isDocumentViewportSettled
    }

    @MainActor
    static func rendererState(_ webView: WKWebView) async throws -> MermaidIntegrationState {
        let script = """
        JSON.stringify((() => {
          const bridge = window.OneViewDocumentBridge;
          if (!bridge || typeof bridge.inspect !== 'function') return null;
          return bridge.inspect();
        })())
        """
        let json = try await evaluate(webView, script)
        guard let data = json.data(using: .utf8),
              let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw MermaidIntegrationError("Renderer state is unavailable")
        }
        return MermaidIntegrationState(payload)
    }

    @MainActor
    static func beginUpdate(
        _ webView: WKWebView,
        revision: Int,
        source: String
    ) async throws -> MermaidSameTurnState {
        let payload = try json([
            "version": TextDocumentBridge.protocolVersion,
            "revision": revision,
            "source": source,
            "presentationProfile": TextDocumentPresentationProfile.markdown.bridgePayload,
            "isEditable": true,
            "vocabulary": TextRendererVocabulary.localized().bridgePayload,
        ])
        let script = """
        JSON.stringify((() => {
          const bridge = window.OneViewDocumentBridge;
          const before = bridge.inspect();
          const current = bridge.inspect();
          const request = { ...\(payload), documentID: "candidate-\(revision)",
            documentBaseURL: current.documentBaseURL, resourceBaseURL: current.resourceBaseURL };
          window.__oneviewPendingUpdate = (async () => {
            await bridge.prepareDocument(request);
            await bridge.installPreparedDocument(request.revision);
            return bridge.acknowledgeCommit(request.revision);
          })().catch(error => ({ error: String(error) }));
          const during = bridge.inspect();
          return { before, during };
        })())
        """
        let value = try await evaluate(webView, script)
        guard let data = value.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let before = object["before"] as? [String: Any],
              let during = object["during"] as? [String: Any]
        else {
            throw MermaidIntegrationError("Same-turn state is unavailable")
        }
        return MermaidSameTurnState(before: before, during: during)
    }

    @MainActor
    static func beginRejectedUpdate(
        _ webView: WKWebView,
        revision: Int,
        source: String
    ) async throws {
        let payload = try json([
            "version": TextDocumentBridge.protocolVersion,
            "revision": revision,
            "source": source,
            "presentationProfile": TextDocumentPresentationProfile.markdown.bridgePayload,
            "isEditable": true,
            "vocabulary": TextRendererVocabulary.localized().bridgePayload,
        ])
        let script = """
        (() => {
          const bridge = window.OneViewDocumentBridge;
          const current = bridge.inspect();
          const request = { ...\(payload), documentID: "candidate-\(revision)",
            documentBaseURL: current.documentBaseURL, resourceBaseURL: current.resourceBaseURL };
          window.__oneviewRejectedUpdate = (async () => {
            await bridge.prepareDocument(request);
            await bridge.installPreparedDocument(request.revision);
            return bridge.acknowledgeCommit(request.revision);
          })().catch(() => null);
          return 'started';
        })()
        """
        _ = try await evaluate(webView, script)
    }

    @MainActor
    static func beginCompetingUpdates(
        _ webView: WKWebView,
        oldRevision: Int,
        oldSource: String,
        newRevision: Int,
        newSource: String
    ) async throws {
        let oldPayload = try json([
            "version": TextDocumentBridge.protocolVersion,
            "revision": oldRevision,
            "source": oldSource,
            "presentationProfile": TextDocumentPresentationProfile.markdown.bridgePayload,
            "isEditable": true,
            "vocabulary": TextRendererVocabulary.localized().bridgePayload,
        ])
        let newPayload = try json([
            "version": TextDocumentBridge.protocolVersion,
            "revision": newRevision,
            "source": newSource,
            "presentationProfile": TextDocumentPresentationProfile.markdown.bridgePayload,
            "isEditable": true,
            "vocabulary": TextRendererVocabulary.localized().bridgePayload,
        ])
        let script = """
        (() => {
          const bridge = window.OneViewDocumentBridge;
          const current = bridge.inspect();
          const context = { documentBaseURL: current.documentBaseURL,
            resourceBaseURL: current.resourceBaseURL };
          const obsolete = { ...\(oldPayload), ...context, documentID: "candidate-\(oldRevision)" };
          const newest = { ...\(newPayload), ...context, documentID: "candidate-\(newRevision)" };
          const transact = async (request) => {
            const prepared = await bridge.prepareDocument(request);
            if (prepared.status !== 'prepared') return prepared;
            await bridge.installPreparedDocument(request.revision);
            return bridge.acknowledgeCommit(request.revision);
          };
          window.__oneviewObsoleteUpdate = transact(obsolete).catch(() => null);
          window.__oneviewNewestUpdate = transact(newest).catch(() => null);
          return 'started';
        })()
        """
        _ = try await evaluate(webView, script)
    }

    @MainActor
    static func evaluate(_ webView: WKWebView, _ script: String) async throws -> String {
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

    @MainActor
    static func callAsync(
        _ webView: WKWebView,
        _ body: String,
        arguments: [String: Any] = [:]
    ) async throws -> String {
        let value = try await WebKitFrameProbe().callAsyncJavaScript(
            body,
            arguments: arguments,
            in: webView,
            timeout: .seconds(45)
        )
        return value as? String ?? ""
    }

    private static func json(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let value = String(data: data, encoding: .utf8) else {
            throw MermaidIntegrationError("Could not encode bridge payload")
        }
        return value
    }

    @MainActor
    private static func findWebView(in view: NSView) -> WKWebView? {
        if let webView = view as? WKWebView { return webView }
        return view.subviews.lazy.compactMap(findWebView).first
    }
}

struct MermaidIntegrationState: CustomStringConvertible {
    let shellLoadCount: Int
    let committedRevision: Int
    let commitCount: Int
    let source: String
    let pending: Bool
    let preparedDocumentID: String
    let installedDocumentID: String
    let visibleDocumentID: String
    let editorCount: Int
    let engines: [String]
    let officialLoaded: Bool
    let officialBundleLoads: Int
    let workerGeneration: Int
    let workerRestarts: Int
    let workerAssetLoads: Int
    let editorAssetRequests: Int
    let editorAssetLoads: Int
    let editorBlockIndex: Int?
    let cacheHits: Int
    let cacheBytes: Int
    let cacheLimitBytes: Int
    let diagrams: [MermaidIntegrationDiagramState]
    let resourceURLs: [String]
    let lastError: String?
    let beautifulFailureCode: String?

    init(_ payload: [String: Any]) {
        shellLoadCount = payload["shellLoadCount"] as? Int ?? 0
        committedRevision = payload["committedRevision"] as? Int ?? 0
        commitCount = payload["commitCount"] as? Int ?? 0
        source = payload["source"] as? String ?? ""
        pending = payload["pending"] as? Bool ?? false
        preparedDocumentID = payload["preparedDocumentID"] as? String ?? ""
        installedDocumentID = payload["installedDocumentID"] as? String ?? ""
        visibleDocumentID = payload["visibleDocumentID"] as? String ?? ""
        editorCount = payload["cmEditorCount"] as? Int ?? 0
        engines = payload["engines"] as? [String] ?? []
        officialLoaded = payload["officialLoaded"] as? Bool ?? false
        let renderer = payload["renderer"] as? [String: Any] ?? [:]
        officialBundleLoads = renderer["officialBundleLoads"] as? Int ?? 0
        let worker = renderer["worker"] as? [String: Any] ?? [:]
        workerGeneration = worker["generation"] as? Int ?? 0
        workerRestarts = worker["restarts"] as? Int ?? 0
        workerAssetLoads = worker["assetLoads"] as? Int ?? 0
        let editor = payload["editor"] as? [String: Any] ?? [:]
        let editorAsset = editor["asset"] as? [String: Any] ?? [:]
        editorAssetRequests = editorAsset["requests"] as? Int ?? 0
        editorAssetLoads = editorAsset["loads"] as? Int ?? 0
        editorBlockIndex = editor["blockIndex"] as? Int
        let cache = renderer["cache"] as? [String: Any] ?? [:]
        cacheHits = cache["hits"] as? Int ?? 0
        cacheBytes = cache["bytes"] as? Int ?? 0
        cacheLimitBytes = cache["limitBytes"] as? Int ?? 0
        diagrams = (payload["diagrams"] as? [[String: Any]] ?? []).map(MermaidIntegrationDiagramState.init)
        resourceURLs = payload["resourceURLs"] as? [String] ?? []
        lastError = payload["lastError"] as? String
        beautifulFailureCode = renderer["lastBeautifulFailureCode"] as? String
    }

    static let empty = MermaidIntegrationState([:])

    var description: String {
        let failure = beautifulFailureCode ?? "none"
        let error = lastError ?? "none"
        return "revision=\(committedRevision), commits=\(commitCount), engines=\(engines), " +
            "beautifulFailure=\(failure), error=\(error)"
    }
}

struct MermaidIntegrationDiagramState {
    let hasShadowRoot: Bool
    let svgPresent: Bool
    let ids: [String]
    let labels: [String]
    let role: String?
    let ariaLabelledBy: String?

    init(_ payload: [String: Any]) {
        hasShadowRoot = payload["hasShadowRoot"] as? Bool ?? false
        svgPresent = payload["svgPresent"] as? Bool ?? false
        ids = payload["ids"] as? [String] ?? []
        labels = payload["labels"] as? [String] ?? []
        role = payload["role"] as? String
        ariaLabelledBy = payload["ariaLabelledBy"] as? String
    }
}

struct MermaidSameTurnState {
    let beforeSource: String
    let duringSource: String
    let beforeRevision: Int
    let duringRevision: Int
    let beforeCommitCount: Int
    let duringCommitCount: Int

    init(before: [String: Any], during: [String: Any]) {
        beforeSource = before["source"] as? String ?? ""
        duringSource = during["source"] as? String ?? ""
        beforeRevision = before["committedRevision"] as? Int ?? 0
        duringRevision = during["committedRevision"] as? Int ?? 0
        beforeCommitCount = before["commitCount"] as? Int ?? 0
        duringCommitCount = during["commitCount"] as? Int ?? 0
    }
}

struct MermaidIntegrationError: Error {
    let message: String

    init(_ message: String) {
        self.message = message
    }
}
