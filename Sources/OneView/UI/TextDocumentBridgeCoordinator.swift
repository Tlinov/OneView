import AppKit
import Foundation
@preconcurrency import WebKit

@MainActor
struct TextDocumentBridgeCandidate {
    let document: TextDocumentBridgeDocument
    let update: TextDocumentSurfaceUpdate
}

@MainActor
final class TextDocumentBridgeCoordinator: NSObject {
    static let messageHandlerName = "oneviewDocument"

    var replaceSource: @MainActor (String) -> Bool
    let assetSchemeHandler = DocumentRendererAssetSchemeHandler()
    let resourceSchemeHandler = DocumentResourceSchemeHandler()

    private let shellProvider: () throws -> String
    private let frameProbe: WebKitFrameProbe
    private let viewportTransition: TextDocumentViewportTransition
    private let editingGate = TextDocumentEditingGate()
    private let diagramActions = DiagramSVGActionController()
    private let referenceNavigator: DocumentReferenceNavigator
    private var loadedDocumentURL: URL?
    private var loadedBaseURL: URL?
    private var activeDocumentID = ""
    private var lastSeenSourceRevision = -1
    private var expectsSourceEcho = false
    private var revisionHighWatermark = 0
    private var retainedCandidateIDs: Set<String> = []
    private var runtimeFlight: Task<Void, Error>?
    private var runtimeGate: TextDocumentRuntimeGate?
    private var shellNavigation: WKNavigation?
    private var isLoadingShell = false
    private var hasLoadedShell = false
    private var terminalRuntimeFailure: Error?
    private var runtimeFailureHandler: (@MainActor (Error) -> Void)?

    init(
        replaceSource: @escaping @MainActor (String) -> Bool,
        viewportMemory: TextDocumentViewportMemory = TextDocumentViewportMemory(),
        shellProvider: @escaping () throws -> String = TextDocumentHTML.shell,
        referenceNavigator: DocumentReferenceNavigator = DocumentReferenceNavigator(),
        frameProbe: WebKitFrameProbe = WebKitFrameProbe()
    ) {
        self.replaceSource = replaceSource
        viewportTransition = TextDocumentViewportTransition(memory: viewportMemory)
        self.shellProvider = shellProvider
        self.referenceNavigator = referenceNavigator
        self.frameProbe = frameProbe
    }

    func onRuntimeFailure(_ handler: @escaping @MainActor (Error) -> Void) {
        runtimeFailureHandler = handler
        if let terminalRuntimeFailure { handler(terminalRuntimeFailure) }
    }

    func makeCandidate(
        _ update: TextDocumentSurfaceUpdate,
        in webView: TextDocumentWebView
    ) -> TextDocumentBridgeCandidate {
        revisionHighWatermark += 1
        let documentID = UUID().uuidString
        let documentRoot = update.documentURL.standardizedFileURL.deletingLastPathComponent()
        let resourceBaseURL = resourceSchemeHandler.register(
            documentID: documentID,
            root: documentRoot
        )
        retainedCandidateIDs.insert(documentID)
        viewportTransition.prepare(
            documentID: documentID,
            arriving: update.documentURL,
            leaving: loadedDocumentURL,
            in: webView
        )
        retainDocumentResources()
        return TextDocumentBridgeCandidate(
            document: TextDocumentBridgeDocument(
                documentID: documentID,
                revision: revisionHighWatermark,
                source: update.source,
                presentationProfile: update.presentationProfile,
                documentBaseURL: documentRoot,
                resourceBaseURL: resourceBaseURL,
                isEditable: update.isEditable
            ),
            update: update
        )
    }

    func prepare(
        _ candidate: TextDocumentBridgeCandidate,
        in webView: TextDocumentWebView,
        deadline: PresentationReadinessDeadline
    ) async throws -> TextDocumentBridgeReceipt {
        try await ensureRuntime(in: webView, deadline: deadline)
        let receipt = try await invoke(
            "prepareDocument",
            candidate: candidate,
            in: webView,
            deadline: deadline
        )
        guard receipt.status == "prepared" else {
            throw TextDocumentBridgeError.failed(code: "prepare_\(receipt.status)")
        }
        return receipt
    }

    func install(
        _ candidate: TextDocumentBridgeCandidate,
        in webView: TextDocumentWebView,
        deadline: PresentationReadinessDeadline
    ) async throws -> TextDocumentBridgeReceipt {
        let receipt = try await invoke(
            "installPreparedDocument",
            candidate: candidate,
            in: webView,
            deadline: deadline
        )
        guard receipt.status == "installed",
              receipt.visibleDocumentID == candidate.document.documentID
        else { throw TextDocumentBridgeError.failed(code: "install_\(receipt.status)") }
        return receipt
    }

    func acknowledgeInstalled(
        _ candidate: TextDocumentBridgeCandidate,
        in webView: TextDocumentWebView,
        deadline: PresentationReadinessDeadline
    ) async throws {
        let receipt = try await invoke(
            "acknowledgeCommit",
            candidate: candidate,
            in: webView,
            deadline: deadline
        )
        guard receipt.status == "committed",
              receipt.visibleDocumentID == candidate.document.documentID
        else { throw TextDocumentBridgeError.failed(code: "acknowledge_\(receipt.status)") }
    }

    func finalizeInstalled(
        _ candidate: TextDocumentBridgeCandidate,
        in webView: TextDocumentWebView,
        deadline: PresentationReadinessDeadline
    ) async throws {
        let receipt = try await invoke(
            "finalizeCommit",
            candidate: candidate,
            in: webView,
            deadline: deadline
        )
        guard receipt.status == "finalized",
              receipt.visibleDocumentID == candidate.document.documentID
        else { throw TextDocumentBridgeError.failed(code: "finalize_\(receipt.status)") }
    }

    func activate(
        _ candidate: TextDocumentBridgeCandidate,
        behavior: TextDocumentSurfaceBehavior,
        in webView: TextDocumentWebView
    ) {
        activateCandidate(candidate, behavior: behavior, in: webView)
    }

    func rollback(
        _ candidate: TextDocumentBridgeCandidate,
        in webView: TextDocumentWebView,
        deadline: PresentationReadinessDeadline
    ) async throws -> TextDocumentBridgeReceipt {
        let receipt = try await invoke(
            "rollbackCommit",
            candidate: candidate,
            in: webView,
            deadline: deadline
        )
        guard receipt.status == "rolledBack",
              receipt.visibleDocumentID == activeDocumentID
        else { throw TextDocumentBridgeError.failed(code: "rollback_\(receipt.status)") }
        retainedCandidateIDs.remove(candidate.document.documentID)
        viewportTransition.discard(documentID: candidate.document.documentID)
        retainDocumentResources()
        return receipt
    }

    func discard(
        _ candidate: TextDocumentBridgeCandidate,
        in webView: TextDocumentWebView,
        deadline: PresentationReadinessDeadline
    ) async throws -> TextDocumentBridgeReceipt? {
        var receipt: TextDocumentBridgeReceipt?
        if hasLoadedShell {
            let outcome = try await invoke(
                "discardPreparedDocument",
                candidate: candidate,
                in: webView,
                deadline: deadline
            )
            guard outcome.status == "discarded" || outcome.status == "rolledBack" else {
                throw TextDocumentBridgeError.failed(code: "discard_\(outcome.status)")
            }
            receipt = outcome
        }
        retainedCandidateIDs.remove(candidate.document.documentID)
        viewportTransition.discard(documentID: candidate.document.documentID)
        retainDocumentResources()
        return receipt
    }

    func updateActive(
        _ update: TextDocumentSurfaceUpdate,
        behavior: TextDocumentSurfaceBehavior,
        in webView: TextDocumentWebView
    ) -> Bool {
        configure(webView, update: update, behavior: behavior)
        replaceSource = update.replaceSource
        editingGate.updateCurrent(
            documentID: activeDocumentID,
            acceptsEdits: update.isEditable,
            in: webView
        )
        guard update.sourceRevision >= 0,
              update.sourceRevision != lastSeenSourceRevision
        else { return false }
        lastSeenSourceRevision = update.sourceRevision
        if expectsSourceEcho {
            expectsSourceEcho = false
            return false
        }
        return true
    }

    func captureViewport(in webView: WKWebView) {
        guard let loadedDocumentURL else { return }
        viewportTransition.capture(documentURL: loadedDocumentURL, in: webView)
    }

    func releaseDocumentResources() {
        retainedCandidateIDs.removeAll()
        activeDocumentID = ""
        resourceSchemeHandler.retain(documentIDs: [])
    }
}

extension TextDocumentBridgeCoordinator: WKNavigationDelegate {
    func webView(
        _: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        switch TextDocumentWebNavigationPolicy.decision(
            for: navigationAction,
            isLoadingShell: isLoadingShell
        ) {
        case .allow:
            decisionHandler(.allow)
        case .activateReference:
            referenceNavigator.activate(navigationAction, documentRoot: loadedBaseURL)
            decisionHandler(.cancel)
        case .cancel:
            decisionHandler(.cancel)
        }
    }

    func webView(_: WKWebView, didFinish navigation: WKNavigation!) {
        if let shellNavigation, navigation === shellNavigation {
            self.shellNavigation = nil
        }
    }

    func webView(_: WKWebView, didFail navigation: WKNavigation!, withError _: Error) {
        failNavigation(navigation)
    }

    func webView(
        _: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError _: Error
    ) {
        failNavigation(navigation)
    }

    func webViewWebContentProcessDidTerminate(_: WKWebView) {
        finishRuntimeFailure(TextDocumentBridgeError.failed(code: "web_process_terminated"))
    }
}

extension TextDocumentBridgeCoordinator: WKScriptMessageHandler {
    func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.messageHandlerName,
              let body = message.body as? [String: Any],
              let kind = body["kind"] as? String
        else { return }
        switch kind {
        case "runtimeReady":
            receiveRuntimeReady(body, in: message.webView)
        case "runtimeFailed":
            finishRuntimeFailure(TextDocumentBridgeError.failed(
                code: body["code"] as? String ?? "runtime_failed"
            ))
        case "sourceChanged":
            receiveSourceChange(body, in: message.webView)
        case "visibleDocumentChanged":
            editingGate.reconcile(in: message.webView)
        case "diagramMenu":
            diagramActions.presentMenu(
                from: body,
                expectedDocumentID: activeDocumentID,
                in: message.webView
            )
        case "referenceActivated":
            referenceNavigator.activate(
                body,
                expectedDocumentID: activeDocumentID,
                documentRoot: loadedBaseURL
            )
        default:
            break
        }
    }
}

private extension TextDocumentBridgeCoordinator {
    func ensureRuntime(
        in webView: TextDocumentWebView,
        deadline: PresentationReadinessDeadline
    ) async throws {
        if hasLoadedShell { return }
        if let terminalRuntimeFailure { throw terminalRuntimeFailure }
        if let runtimeFlight {
            try await awaitRuntimeFlight(runtimeFlight)
            try Task.checkCancellation()
            return
        }
        let gate = TextDocumentRuntimeGate()
        runtimeGate = gate
        let timeout = try deadline.remaining(timedOutAs: TextDocumentBridgeError.timedOut)
        let task = Task { @MainActor in
            try await gate.value(timeout: timeout)
        }
        runtimeFlight = task
        if !isLoadingShell { loadShell(in: webView) }
        do {
            try await awaitRuntimeFlight(task)
            runtimeFlight = nil
            runtimeGate = nil
            try Task.checkCancellation()
        } catch {
            runtimeFlight = nil
            runtimeGate = nil
            isLoadingShell = false
            shellNavigation = nil
            webView.stopLoading()
            throw error
        }
    }

    func awaitRuntimeFlight(_ task: Task<Void, Error>) async throws {
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func loadShell(in webView: WKWebView) {
        do {
            isLoadingShell = true
            shellNavigation = try webView.loadHTMLString(
                shellProvider(),
                baseURL: URL(string: "oneview-renderer://assets/shell.html")
            )
            guard shellNavigation != nil else {
                throw TextDocumentBridgeError.failed(code: "shell_navigation_missing")
            }
        } catch {
            finishRuntimeFailure(error)
        }
    }

    func receiveRuntimeReady(_ body: [String: Any], in webView: WKWebView?) {
        guard runtimeGate != nil else { return }
        guard body["version"] as? Int == TextDocumentBridge.protocolVersion,
              let webView,
              terminalRuntimeFailure == nil
        else {
            finishRuntimeFailure(TextDocumentBridgeError.failed(code: "protocol_mismatch"))
            return
        }
        isLoadingShell = false
        hasLoadedShell = true
        (webView as? TextDocumentWebView)?.prepareDocumentViewport()
        editingGate.bridgeDidLoad(in: webView)
        runtimeGate?.succeed()
    }

    func finishRuntimeFailure(_ error: Error) {
        guard terminalRuntimeFailure == nil else { return }
        terminalRuntimeFailure = error
        isLoadingShell = false
        hasLoadedShell = false
        runtimeGate?.fail(error)
        runtimeFailureHandler?(error)
    }

    func failNavigation(_ navigation: WKNavigation?) {
        if let shellNavigation, navigation === shellNavigation {
            self.shellNavigation = nil
            finishRuntimeFailure(TextDocumentBridgeError.failed(code: "shell_navigation_failed"))
        }
    }

    func invoke(
        _ operation: String,
        candidate: TextDocumentBridgeCandidate,
        in webView: WKWebView,
        deadline: PresentationReadinessDeadline
    ) async throws -> TextDocumentBridgeReceipt {
        let value: Any?
        do {
            value = try await frameProbe.callAsyncJavaScript(
                TextDocumentBridge.operationScript,
                arguments: [
                    "operation": operation,
                    "payload": candidate.document.bridgePayload,
                    "revision": candidate.document.revision,
                ],
                in: webView,
                timeout: deadline.remaining(timedOutAs: TextDocumentBridgeError.timedOut)
            )
            try deadline.check(timedOutAs: TextDocumentBridgeError.timedOut)
        } catch PresentationPreparationError.timedOut {
            throw TextDocumentBridgeError.timedOut
        }
        guard let envelope = value as? [String: Any] else {
            throw TextDocumentBridgeError.invalidResponse
        }
        guard envelope["ok"] as? Bool == true else {
            throw TextDocumentBridgeError.failed(
                code: envelope["errorCode"] as? String ?? "bridge_internal"
            )
        }
        guard let result = envelope["result"] as? [String: Any],
              let status = result["status"] as? String
        else { throw TextDocumentBridgeError.invalidResponse }
        return TextDocumentBridgeReceipt(
            status: status,
            visibleDocumentID: result["visibleDocumentID"] as? String ?? "",
            visibleGeneration: (result["visibleGeneration"] as? NSNumber)?.intValue ?? 0
        )
    }

    func activateCandidate(
        _ candidate: TextDocumentBridgeCandidate,
        behavior: TextDocumentSurfaceBehavior,
        in webView: TextDocumentWebView
    ) {
        let update = candidate.update
        loadedDocumentURL = update.documentURL.standardizedFileURL
        loadedBaseURL = loadedDocumentURL?.deletingLastPathComponent()
        activeDocumentID = candidate.document.documentID
        lastSeenSourceRevision = update.sourceRevision
        expectsSourceEcho = false
        replaceSource = update.replaceSource
        retainedCandidateIDs = [activeDocumentID]
        configure(webView, update: update, behavior: behavior)
        editingGate.updateCurrent(
            documentID: activeDocumentID,
            acceptsEdits: update.isEditable,
            in: webView
        )
        editingGate.showCommittedDocument(activeDocumentID)
        viewportTransition.acceptCommit(documentID: activeDocumentID)
        retainDocumentResources()
    }

    func configure(
        _ webView: TextDocumentWebView,
        update: TextDocumentSurfaceUpdate,
        behavior: TextDocumentSurfaceBehavior
    ) {
        webView.updateRepresentation(
            documentURL: update.documentURL,
            horizontalNavigationEnabled: behavior.horizontalNavigationEnabled,
            canNavigateHorizontally: behavior.canNavigateHorizontally,
            navigateHorizontally: behavior.navigateHorizontally
        )
        webView.windowScaler = behavior.windowScaler
        webView.consume(behavior.command)
    }

    func receiveSourceChange(_ body: [String: Any], in webView: WKWebView?) {
        guard let source = body["source"] as? String,
              body["documentID"] as? String == activeDocumentID,
              let revision = body["revision"] as? Int,
              revision > 0
        else { return }
        revisionHighWatermark = max(revisionHighWatermark, revision + 1)
        guard editingGate.acceptsSourceChanges else { return }
        guard replaceSource(source) else {
            editingGate.reconcile(in: webView)
            return
        }
        expectsSourceEcho = true
    }

    func retainDocumentResources() {
        var documentIDs = retainedCandidateIDs
        if !activeDocumentID.isEmpty { documentIDs.insert(activeDocumentID) }
        resourceSchemeHandler.retain(documentIDs: documentIDs)
    }
}

@MainActor
private final class TextDocumentRuntimeGate {
    private var continuation: CheckedContinuation<Void, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var result: Result<Void, Error>?

    func value(timeout: Duration) async throws {
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let result {
                    continuation.resume(with: result)
                    return
                }
                self.continuation = continuation
                timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: max(timeout, .zero))
                    guard !Task.isCancelled else { return }
                    self?.fail(TextDocumentBridgeError.timedOut)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancel()
            }
        }
    }

    func succeed() {
        resolve(.success(()))
    }

    func fail(_ error: Error) {
        resolve(.failure(error))
    }

    func cancel() {
        resolve(.failure(CancellationError()))
    }

    private func resolve(_ result: Result<Void, Error>) {
        guard self.result == nil else { return }
        self.result = result
        timeoutTask?.cancel()
        timeoutTask = nil
        continuation?.resume(with: result)
        continuation = nil
    }
}
