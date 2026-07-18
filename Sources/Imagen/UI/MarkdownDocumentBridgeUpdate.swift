import Foundation

struct MarkdownDocumentBridgeUpdate {
    static let protocolVersion = 3
    static let invocationScript = """
    const bridge = window.ImagenDocumentBridge;
    if (!bridge || typeof bridge.update !== 'function') {
      throw new Error('ImagenDocumentBridge.update is unavailable');
    }
    try {
      const result = await bridge.update(payload);
      window.webkit.messageHandlers.imagenDocument.postMessage({
        kind: 'updateComplete',
        documentID: payload.documentID,
        revision: payload.revision,
        status: result.status,
        visibleDocumentID: result.visibleDocumentID,
        visibleGeneration: result.visibleGeneration
      });
    } catch (error) {
      const state = bridge.inspect();
      window.webkit.messageHandlers.imagenDocument.postMessage({
        kind: 'updateFailed',
        documentID: payload.documentID,
        revision: payload.revision,
        status: 'failed',
        error: String(error),
        visibleDocumentID: state.visibleDocumentID,
        visibleGeneration: state.visibleGeneration
      });
    }
    """

    let documentID: String
    let revision: Int
    let source: String
    let editingProfile: MarkdownDocumentEditingProfile
    let documentBaseURL: URL
    let resourceBaseURL: URL

    var bridgePayload: [String: Any] {
        [
            "version": Self.protocolVersion,
            "documentID": documentID,
            "revision": revision,
            "source": source,
            "editingProfile": editingProfile.bridgePayload,
            "documentBaseURL": documentBaseURL.absoluteString,
            "resourceBaseURL": resourceBaseURL.absoluteString,
        ]
    }

    func shouldRetryEvaluation(
        currentDocumentID: String,
        revisionHighWatermark: Int,
        lastCompletedRevision: Int,
        hasLoadedShell: Bool,
        hasPendingUpdate: Bool
    ) -> Bool {
        hasLoadedShell
            && !hasPendingUpdate
            && documentID == currentDocumentID
            && revision == revisionHighWatermark
            && revision > lastCompletedRevision
    }
}

extension MarkdownDocumentEditingProfile {
    var bridgePayload: [String: String] {
        switch self {
        case .markdown:
            ["kind": "markdown"]
        case let .standaloneMermaid(documentPrefix, documentSuffix):
            [
                "kind": "standaloneMermaid",
                "documentPrefix": documentPrefix,
                "documentSuffix": documentSuffix,
            ]
        }
    }
}
