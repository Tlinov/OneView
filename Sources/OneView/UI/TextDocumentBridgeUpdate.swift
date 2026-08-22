import Foundation

struct TextDocumentBridgeUpdate {
    static let protocolVersion = 5
    static let invocationScript = """
    const bridge = window.OneViewDocumentBridge;
    if (!bridge || typeof bridge.update !== 'function') {
      throw new Error('OneViewDocumentBridge.update is unavailable');
    }
    try {
      const result = await bridge.update(payload);
      window.webkit.messageHandlers.oneviewDocument.postMessage({
        kind: 'updateComplete',
        documentID: payload.documentID,
        revision: payload.revision,
        status: result.status,
        visibleDocumentID: result.visibleDocumentID,
        visibleGeneration: result.visibleGeneration
      });
    } catch (error) {
      const state = bridge.inspect();
      window.webkit.messageHandlers.oneviewDocument.postMessage({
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
    let presentationProfile: TextDocumentPresentationProfile
    let documentBaseURL: URL
    let resourceBaseURL: URL

    var bridgePayload: [String: Any] {
        [
            "version": Self.protocolVersion,
            "documentID": documentID,
            "revision": revision,
            "source": source,
            "presentationProfile": presentationProfile.bridgePayload,
            "documentBaseURL": documentBaseURL.absoluteString,
            "resourceBaseURL": resourceBaseURL.absoluteString,
        ]
    }
}

extension TextDocumentPresentationProfile {
    var bridgePayload: [String: String] {
        switch self {
        case .markdown:
            ["kind": "markdown"]
        case .mermaid:
            ["kind": "mermaid"]
        case let .source(syntax):
            [
                "kind": "source",
                "language": syntax.rawValue,
                "wrapsLines": String(syntax.wrapsLines),
            ]
        }
    }
}
