import AppKit
import Foundation
import WebKit

struct TextDocumentCommitReceipt: Equatable {
    let documentID: String
    let revision: Int
}

@MainActor
final class TextDocumentPreviewCoordinator: NSObject {
    static let messageHandlerName = "oneviewDocument"

    var replaceSource: @MainActor (String) -> Bool
    let assetSchemeHandler = DocumentRendererAssetSchemeHandler()
    let resourceSchemeHandler = DocumentResourceSchemeHandler()
    private let shellProvider: () throws -> String
    private var loadedDocumentURL: URL?
    private var loadedPresentationSessionID: UUID?
    private var loadedBaseURL: URL?
    private var documentID = ""
    private var documentResourceBaseURL: URL?
    private var isLoadingShell = false
    private var isLoadingFailurePage = false
    private var hasLoadedShell = false
    private var shellNavigation: WKNavigation?
    private var failureNavigation: WKNavigation?
    private var latestSource: String?
    private var latestPresentationProfile: TextDocumentPresentationProfile = .markdown
    private var transitionDocumentIDs: Set<String> = []
    private var lastAcceptedSource: String?
    private var lastSeenSourceRevision = -1
    private var expectsSourceEcho = false
    private var lastCompletedRevision = 0
    private var lastCommittedRevision = 0
    private var revisionHighWatermark = 0
    private var pendingUpdate: TextDocumentBridgeUpdate?
    private var inFlightUpdates: [Int: TextDocumentBridgeUpdate] = [:]
    private let viewportTransition: TextDocumentViewportTransition
    private let editingGate = TextDocumentEditingGate()
    private let diagramActions = DiagramSVGActionController()
    private let referenceNavigator: DocumentReferenceNavigator

    init(
        replaceSource: @escaping @MainActor (String) -> Bool,
        viewportMemory: TextDocumentViewportMemory = TextDocumentViewportMemory(),
        shellProvider: @escaping () throws -> String = TextDocumentHTML.shell,
        referenceNavigator: DocumentReferenceNavigator = DocumentReferenceNavigator()
    ) {
        self.replaceSource = replaceSource
        viewportTransition = TextDocumentViewportTransition(memory: viewportMemory)
        self.shellProvider = shellProvider
        self.referenceNavigator = referenceNavigator
    }

    @discardableResult
    func update(
        _ webView: WKWebView,
        source: String,
        sourceRevision: Int = -1,
        presentationSessionID: UUID? = nil,
        presentationProfile: TextDocumentPresentationProfile,
        documentURL: URL,
        isEditable: Bool
    ) -> TextDocumentCommitReceipt {
        let documentURL = documentURL.standardizedFileURL
        let presentationChanged = if let presentationSessionID {
            presentationSessionID != loadedPresentationSessionID
        } else {
            loadedPresentationSessionID != nil || documentURL != loadedDocumentURL
        }
        if !presentationChanged {
            editingGate.updateCurrent(
                documentID: documentID,
                acceptsEdits: isEditable,
                in: webView
            )
        }
        // Ревизия источника — O(1)-щит горячего пути ввода: эхо собственной
        // правки и повторные пере-оценки SwiftUI не платят строковых сравнений.
        if !presentationChanged, sourceRevision >= 0 {
            if sourceRevision == lastSeenSourceRevision { return currentCommitReceipt }
            lastSeenSourceRevision = sourceRevision
            if expectsSourceEcho {
                expectsSourceEcho = false
                latestSource = source
                lastAcceptedSource = source
                return currentCommitReceipt
            }
        }
        let baseURL = documentURL.deletingLastPathComponent()
        if presentationChanged {
            if !documentID.isEmpty {
                transitionDocumentIDs.insert(documentID)
            }
            let previousDocumentURL = loadedDocumentURL
            loadedDocumentURL = documentURL
            loadedPresentationSessionID = presentationSessionID
            loadedBaseURL = baseURL
            documentID = UUID().uuidString
            documentResourceBaseURL = resourceSchemeHandler.register(documentID: documentID, root: baseURL)
            lastAcceptedSource = nil
            lastSeenSourceRevision = -1
            expectsSourceEcho = false
            pendingUpdate = nil
            viewportTransition.prepare(
                documentID: documentID,
                arriving: documentURL,
                leaving: previousDocumentURL,
                in: webView
            )
        }
        latestSource = source
        latestPresentationProfile = presentationProfile
        editingGate.updateCurrent(documentID: documentID, acceptsEdits: isEditable, in: webView)

        // Editor revisions have no native in-flight entry but obsolete every older update.
        let latestPostedUpdate = inFlightUpdates[revisionHighWatermark]
        let latestPostMatches = latestPostedUpdate?.documentID == documentID
            && latestPostedUpdate?.source == source
            && latestPostedUpdate?.presentationProfile == presentationProfile
        guard lastAcceptedSource != source,
              pendingUpdate?.source != source || pendingUpdate?.presentationProfile != presentationProfile,
              !latestPostMatches
        else { return currentCommitReceipt }

        return enqueueBridgeUpdate(source, presentationProfile: presentationProfile, in: webView)
    }

    func hasCommitted(_ receipt: TextDocumentCommitReceipt) -> Bool {
        documentID == receipt.documentID
            && lastCommittedRevision >= receipt.revision
            && editingGate.visibleDocumentID == receipt.documentID
    }

    func releaseDocumentResources() {
        resourceSchemeHandler.retain(documentIDs: [])
    }

    func captureViewport(in webView: WKWebView) {
        guard let loadedDocumentURL else { return }
        viewportTransition.capture(documentURL: loadedDocumentURL, in: webView)
    }
}

extension TextDocumentPreviewCoordinator: WKNavigationDelegate {
    func webView(
        _: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        switch TextDocumentWebNavigationPolicy.decision(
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

    func webView(_: WKWebView, didFinish navigation: WKNavigation!) {
        if let shellNavigation, navigation === shellNavigation {
            self.shellNavigation = nil
            isLoadingShell = false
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
        transitionDocumentIDs.removeAll()
        lastCommittedRevision = 0
        editingGate.bridgeDidReset()
        lastAcceptedSource = nil
        revisionHighWatermark += 1
        pendingUpdate = TextDocumentBridgeUpdate(
            documentID: documentID,
            revision: revisionHighWatermark,
            source: latestSource,
            presentationProfile: latestPresentationProfile,
            documentBaseURL: loadedBaseURL,
            resourceBaseURL: documentResourceBaseURL
        )
        retainDocumentResources()
        loadShell(in: webView)
    }
}

extension TextDocumentPreviewCoordinator: WKScriptMessageHandler {
    func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.messageHandlerName,
              let body = message.body as? [String: Any],
              let kind = body["kind"] as? String
        else { return }

        switch kind {
        case "runtimeReady":
            receiveRuntimeReady(body, in: message.webView)
        case "runtimeFailed":
            receiveRuntimeFailure(body, in: message.webView)
        case "sourceChanged":
            receiveSourceChange(body, in: message.webView)
        case "visibleDocumentChanged":
            receiveVisibleDocument(body)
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

private extension TextDocumentPreviewCoordinator {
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
                    presentationProfile: latestPresentationProfile,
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
                baseURL: URL(string: "oneview-renderer://assets/shell.html")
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
            TextDocumentHTML.failurePage(message: error.localizedDescription),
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
                    TextDocumentBridgeUpdate.invocationScript,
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
        for update: TextDocumentBridgeUpdate,
        in _: WKWebView
    ) {
        if error != nil { inFlightUpdates.removeValue(forKey: update.revision) }
        retainDocumentResources()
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

    @discardableResult
    func enqueueBridgeUpdate(
        _ source: String,
        presentationProfile: TextDocumentPresentationProfile,
        in webView: WKWebView
    ) -> TextDocumentCommitReceipt {
        guard let loadedBaseURL, let documentResourceBaseURL else {
            return currentCommitReceipt
        }
        revisionHighWatermark += 1
        pendingUpdate = TextDocumentBridgeUpdate(
            documentID: documentID,
            revision: revisionHighWatermark,
            source: source,
            presentationProfile: presentationProfile,
            documentBaseURL: loadedBaseURL,
            resourceBaseURL: documentResourceBaseURL
        )
        retainDocumentResources()

        if hasLoadedShell {
            postPendingUpdate(to: webView)
        } else if !isLoadingShell {
            loadShell(in: webView)
        }
        return currentCommitReceipt
    }

    var currentCommitReceipt: TextDocumentCommitReceipt {
        TextDocumentCommitReceipt(
            documentID: documentID,
            revision: revisionHighWatermark
        )
    }

    func receiveVisibleDocument(_ body: [String: Any]) {
        guard editingGate.acceptVisibleDocument(body) else { return }
        transitionDocumentIDs.removeAll()
        retainDocumentResources()
    }

    func receiveRuntimeReady(_ body: [String: Any], in webView: WKWebView?) {
        guard body["version"] as? Int == TextDocumentBridgeUpdate.protocolVersion,
              let webView,
              isLoadingShell || shellNavigation == nil
        else { return }
        isLoadingShell = false
        hasLoadedShell = true
        (webView as? TextDocumentWebView)?.prepareDocumentViewport()
        editingGate.bridgeDidLoad(in: webView)
        postPendingUpdate(to: webView)
    }

    func receiveRuntimeFailure(_ body: [String: Any], in webView: WKWebView?) {
        guard !hasLoadedShell, let webView else { return }
        let message = body["message"] as? String ?? "Не удалось запустить редактор"
        let source = body["source"] as? String ?? ""
        let line = body["line"] as? Int ?? 0
        let column = body["column"] as? Int ?? 0
        let location = source.isEmpty ? "" : "\n\(source):\(line):\(column)"
        showShellFailure(
            NSError(
                domain: "OneView.TextDocumentRuntime",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: message + location]
            ),
            in: webView
        )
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
