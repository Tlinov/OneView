import AppKit
import Foundation
import WebKit

@MainActor
final class MarkdownDocumentPreviewCoordinator: NSObject {
    static let messageHandlerName = "imagenDocument"

    var replaceSource: (String) -> Bool
    let resourceSchemeHandler = DocumentResourceSchemeHandler()
    private let shellProvider: () throws -> String
    private var loadedDocumentURL: URL?
    private var loadedBaseURL: URL?
    private var documentID = ""
    private var documentResourceBaseURL: URL?
    private var isLoadingShell = false
    private var isLoadingFailurePage = false
    private var hasLoadedShell = false
    private var shellNavigation: WKNavigation?
    private var failureNavigation: WKNavigation?
    private var latestSource: String?
    private var latestEditingProfile: MarkdownDocumentEditingProfile = .markdown
    private var transitionDocumentIDs: Set<String> = []
    private var lastAcceptedSource: String?
    private var lastSeenSourceRevision = -1
    private var expectsSourceEcho = false
    private var lastCompletedRevision = 0
    private var lastCommittedRevision = 0
    private var revisionHighWatermark = 0
    private var pendingUpdate: MarkdownDocumentBridgeUpdate?
    private var inFlightUpdates: [Int: MarkdownDocumentBridgeUpdate] = [:]
    private var evaluationRetryRevision: Int?
    private let viewportTransition: MarkdownDocumentViewportTransition
    private let editingGate = MarkdownDocumentEditingGate()
    private let diagramActions = DiagramSVGActionController()
    private let referenceNavigator: DocumentReferenceNavigator

    init(
        replaceSource: @escaping (String) -> Bool,
        viewportMemory: MarkdownDocumentViewportMemory = MarkdownDocumentViewportMemory(),
        shellProvider: @escaping () throws -> String = MarkdownDocumentHTML.shell,
        referenceNavigator: DocumentReferenceNavigator = DocumentReferenceNavigator()
    ) {
        self.replaceSource = replaceSource
        viewportTransition = MarkdownDocumentViewportTransition(memory: viewportMemory)
        self.shellProvider = shellProvider
        self.referenceNavigator = referenceNavigator
    }

    func update(
        _ webView: WKWebView,
        source: String,
        sourceRevision: Int = -1,
        editingProfile: MarkdownDocumentEditingProfile,
        documentURL: URL,
        isEditable: Bool
    ) {
        let documentURL = documentURL.standardizedFileURL
        if documentURL == loadedDocumentURL {
            editingGate.updateCurrent(
                documentID: documentID,
                acceptsEdits: isEditable,
                in: webView
            )
        }
        // Ревизия источника — O(1)-щит горячего пути ввода: эхо собственной
        // правки и повторные пере-оценки SwiftUI не платят строковых сравнений.
        if documentURL == loadedDocumentURL, sourceRevision >= 0 {
            if sourceRevision == lastSeenSourceRevision { return }
            lastSeenSourceRevision = sourceRevision
            if expectsSourceEcho {
                expectsSourceEcho = false
                latestSource = source
                lastAcceptedSource = source
                return
            }
        }
        let baseURL = documentURL.deletingLastPathComponent()
        if loadedDocumentURL != documentURL {
            if !documentID.isEmpty {
                transitionDocumentIDs.insert(documentID)
            }
            let previousDocumentURL = loadedDocumentURL
            loadedDocumentURL = documentURL
            loadedBaseURL = baseURL
            documentID = UUID().uuidString
            documentResourceBaseURL = resourceSchemeHandler.register(documentID: documentID, root: baseURL)
            lastAcceptedSource = nil
            lastSeenSourceRevision = -1
            expectsSourceEcho = false
            pendingUpdate = nil
            evaluationRetryRevision = nil
            viewportTransition.prepare(
                documentID: documentID,
                arriving: documentURL,
                leaving: previousDocumentURL,
                in: webView
            )
        }
        latestSource = source
        latestEditingProfile = editingProfile
        editingGate.updateCurrent(documentID: documentID, acceptsEdits: isEditable, in: webView)

        // Editor revisions have no native in-flight entry but obsolete every older update.
        let latestPostedUpdate = inFlightUpdates[revisionHighWatermark]
        let latestPostMatches = latestPostedUpdate?.documentID == documentID
            && latestPostedUpdate?.source == source
            && latestPostedUpdate?.editingProfile == editingProfile
        guard lastAcceptedSource != source,
              pendingUpdate?.source != source || pendingUpdate?.editingProfile != editingProfile,
              !latestPostMatches
        else { return }

        enqueueBridgeUpdate(source, editingProfile: editingProfile, in: webView)
    }

    func releaseDocumentResources() {
        resourceSchemeHandler.retain(documentIDs: [])
    }

    func captureViewport(in webView: WKWebView) {
        guard let loadedDocumentURL else { return }
        viewportTransition.capture(documentURL: loadedDocumentURL, in: webView)
    }
}

extension MarkdownDocumentPreviewCoordinator: WKNavigationDelegate {
    func webView(
        _: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        switch MarkdownWebNavigationPolicy.decision(
            for: navigationAction,
            isLoadingShell: isLoadingShell,
            isLoadingFailurePage: isLoadingFailurePage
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

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let shellNavigation, navigation === shellNavigation {
            self.shellNavigation = nil
            isLoadingShell = false
            hasLoadedShell = true
            (webView as? NavigationAwareMarkdownWebView)?.prepareDocumentViewport()
            editingGate.bridgeDidLoad(in: webView)
            postPendingUpdate(to: webView)
            return
        }
        if let failureNavigation, navigation === failureNavigation {
            self.failureNavigation = nil
            isLoadingFailurePage = false
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if let shellNavigation, navigation === shellNavigation {
            showShellFailure(error, in: webView)
            return
        }
        finishFailedFailureNavigation(navigation)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        if let shellNavigation, navigation === shellNavigation {
            showShellFailure(error, in: webView)
            return
        }
        finishFailedFailureNavigation(navigation)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let latestSource,
              let loadedBaseURL,
              let documentResourceBaseURL
        else { return }

        shellNavigation = nil
        failureNavigation = nil
        isLoadingShell = false
        isLoadingFailurePage = false
        hasLoadedShell = false
        inFlightUpdates.removeAll()
        evaluationRetryRevision = nil
        transitionDocumentIDs.removeAll()
        lastCommittedRevision = 0
        editingGate.bridgeDidReset()
        lastAcceptedSource = nil
        revisionHighWatermark += 1
        pendingUpdate = MarkdownDocumentBridgeUpdate(
            documentID: documentID,
            revision: revisionHighWatermark,
            source: latestSource,
            editingProfile: latestEditingProfile,
            documentBaseURL: loadedBaseURL,
            resourceBaseURL: documentResourceBaseURL
        )
        retainDocumentResources()
        loadShell(in: webView)
    }
}

extension MarkdownDocumentPreviewCoordinator: WKScriptMessageHandler {
    func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.messageHandlerName,
              let body = message.body as? [String: Any],
              let kind = body["kind"] as? String
        else { return }

        switch kind {
        case "sourceChanged":
            receiveSourceChange(body, in: message.webView)
        case "visibleDocumentChanged":
            receiveVisibleDocument(body)
        case "editorUpdateComplete", "editorUpdateFailed":
            receiveEditorUpdateResult(body, succeeded: kind == "editorUpdateComplete")
        case "diagramMenu":
            diagramActions.presentMenu(
                from: body,
                expectedDocumentID: documentID,
                in: message.webView
            )
        case "referenceActivated":
            referenceNavigator.activate(body, expectedDocumentID: documentID, documentRoot: loadedBaseURL)
        case "updateComplete", "updateFailed":
            receiveUpdateResult(body, succeeded: kind == "updateComplete")
        default:
            break
        }
        editingGate.reconcile(in: message.webView)
    }
}

private extension MarkdownDocumentPreviewCoordinator {
    func receiveSourceChange(_ body: [String: Any], in webView: WKWebView?) {
        receiveVisibleDocument(body)
        guard let source = body["source"] as? String,
              let sourceDocumentID = body["documentID"] as? String,
              !sourceDocumentID.isEmpty,
              let revision = body["revision"] as? Int,
              revision > 0
        else { return }
        // The editor commits its detached render at the next revision.
        // Reserve it so the next native update always remains newer.
        revisionHighWatermark = max(revisionHighWatermark, revision + 1)
        guard editingGate.acceptsSourceChanges,
              sourceDocumentID == documentID,
              revision >= lastCompletedRevision
        else { return }

        guard replaceSource(source) else {
            if let latestSource, let webView {
                enqueueBridgeUpdate(
                    latestSource,
                    editingProfile: latestEditingProfile,
                    in: webView
                )
            }
            return
        }
        latestSource = source
        lastAcceptedSource = source
        expectsSourceEcho = true
    }

    func finishFailedFailureNavigation(_ navigation: WKNavigation?) {
        if let failureNavigation, navigation === failureNavigation {
            self.failureNavigation = nil
            isLoadingFailurePage = false
        }
    }

    func loadShell(in webView: WKWebView) {
        do {
            isLoadingShell = true
            let shell = try shellProvider()
            shellNavigation = webView.loadHTMLString(
                shell,
                baseURL: URL(string: "imagen-renderer://shell/")
            )
        } catch {
            showShellFailure(error, in: webView)
        }
    }

    func showShellFailure(_ error: Error, in webView: WKWebView) {
        shellNavigation = nil
        isLoadingShell = false
        hasLoadedShell = false
        editingGate.bridgeDidReset()
        failureNavigation = nil
        isLoadingFailurePage = true
        failureNavigation = webView.loadHTMLString(
            MarkdownDocumentHTML.failurePage(message: error.localizedDescription),
            baseURL: nil
        )
    }

    func postPendingUpdate(to webView: WKWebView) {
        guard hasLoadedShell, let update = pendingUpdate else { return }
        pendingUpdate = nil
        inFlightUpdates[update.revision] = update
        Task { [weak self, weak webView] in
            guard let self, let webView else { return }
            do {
                _ = try await webView.callAsyncJavaScript(
                    MarkdownDocumentBridgeUpdate.invocationScript,
                    arguments: ["payload": update.bridgePayload],
                    in: nil,
                    contentWorld: .page
                )
                receiveBridgeEvaluation(nil, for: update, in: webView)
            } catch {
                receiveBridgeEvaluation(error, for: update, in: webView)
            }
        }
    }

    func receiveBridgeEvaluation(
        _ error: (any Error)?,
        for update: MarkdownDocumentBridgeUpdate,
        in webView: WKWebView
    ) {
        if error != nil {
            inFlightUpdates.removeValue(forKey: update.revision)
        } else if evaluationRetryRevision == update.revision {
            evaluationRetryRevision = nil
        }
        let shouldRetry = error != nil && update.shouldRetryEvaluation(
            currentDocumentID: documentID,
            revisionHighWatermark: revisionHighWatermark,
            lastCompletedRevision: lastCompletedRevision,
            hasLoadedShell: hasLoadedShell,
            hasPendingUpdate: pendingUpdate != nil
        )
        if shouldRetry, evaluationRetryRevision != update.revision {
            evaluationRetryRevision = update.revision
            pendingUpdate = update
        }
        retainDocumentResources()
        if pendingUpdate?.revision == update.revision {
            postPendingUpdate(to: webView)
        }
    }

    func receiveUpdateResult(_ body: [String: Any], succeeded: Bool) {
        receiveVisibleDocument(body)
        guard let revision = body["revision"] as? Int,
              let update = inFlightUpdates.removeValue(forKey: revision),
              body["documentID"] as? String == update.documentID
        else { return }

        let isNewestCompletion = revision >= lastCompletedRevision
        lastCompletedRevision = max(lastCompletedRevision, revision)
        let committed = succeeded && body["status"] as? String == "committed"
        if committed, revision > lastCommittedRevision {
            lastCommittedRevision = revision
            editingGate.showCommittedDocument(update.documentID)
            transitionDocumentIDs.removeAll()
        }
        if committed { viewportTransition.acceptCommit(documentID: update.documentID) }
        retainDocumentResources()
        guard isNewestCompletion, update.documentID == documentID else { return }
        if committed {
            lastAcceptedSource = update.source
        }
    }

    func receiveEditorUpdateResult(_ body: [String: Any], succeeded: Bool) {
        receiveVisibleDocument(body)
        guard let revision = body["revision"] as? Int,
              let resultDocumentID = body["documentID"] as? String
        else { return }

        revisionHighWatermark = max(revisionHighWatermark, revision)
        lastCompletedRevision = max(lastCompletedRevision, revision)
        let committed = succeeded && body["status"] as? String == "committed"
        if committed, revision > lastCommittedRevision {
            lastCommittedRevision = revision
            editingGate.showCommittedDocument(resultDocumentID)
            transitionDocumentIDs.removeAll()
        }
        retainDocumentResources()
    }

    func enqueueBridgeUpdate(
        _ source: String,
        editingProfile: MarkdownDocumentEditingProfile,
        in webView: WKWebView
    ) {
        guard let loadedBaseURL, let documentResourceBaseURL else { return }
        revisionHighWatermark += 1
        pendingUpdate = MarkdownDocumentBridgeUpdate(
            documentID: documentID,
            revision: revisionHighWatermark,
            source: source,
            editingProfile: editingProfile,
            documentBaseURL: loadedBaseURL,
            resourceBaseURL: documentResourceBaseURL
        )
        retainDocumentResources()

        if hasLoadedShell {
            postPendingUpdate(to: webView)
        } else if !isLoadingShell {
            loadShell(in: webView)
        }
    }

    func receiveVisibleDocument(_ body: [String: Any]) {
        guard editingGate.acceptVisibleDocument(body) else { return }
        transitionDocumentIDs.removeAll()
        retainDocumentResources()
    }

    func retainDocumentResources() {
        var activeIDs = Set(inFlightUpdates.values.map(\.documentID))
        activeIDs.formUnion(transitionDocumentIDs)
        activeIDs.formUnion([
            documentID,
            editingGate.visibleDocumentID,
            pendingUpdate?.documentID,
        ].compactMap(\.self).filter { !$0.isEmpty })
        resourceSchemeHandler.retain(documentIDs: activeIDs)
    }
}
