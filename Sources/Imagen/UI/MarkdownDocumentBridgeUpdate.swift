import Foundation

struct MarkdownDocumentBridgeUpdate {
    static let protocolVersion = 3

    let documentID: String
    let revision: Int
    let source: String
    let editingProfile: MarkdownDocumentEditingProfile
    let documentBaseURL: URL
    let resourceBaseURL: URL

    func bridgeScript() throws -> String {
        let data = try JSONSerialization.data(withJSONObject: [
            "version": Self.protocolVersion,
            "documentID": documentID,
            "revision": revision,
            "source": source,
            "editingProfile": editingProfile.bridgePayload,
            "documentBaseURL": documentBaseURL.absoluteString,
            "resourceBaseURL": resourceBaseURL.absoluteString,
        ])
        guard let payload = String(data: data, encoding: .utf8) else {
            throw CocoaError(.formatting)
        }
        return try """
        (() => {
          const bridge = window.ImagenDocumentBridge;
          if (!bridge || typeof bridge.update !== 'function') {
            throw new Error('ImagenDocumentBridge.update is unavailable');
          }
          bridge.update(\(payload)).then(result => {
            window.webkit.messageHandlers.imagenDocument.postMessage({
              kind: 'updateComplete',
              documentID: \(Self.jsonString(documentID)),
              revision: \(revision),
              status: result.status,
              visibleDocumentID: result.visibleDocumentID,
              visibleGeneration: result.visibleGeneration
            });
          }).catch(error => {
            const state = bridge.inspect();
            window.webkit.messageHandlers.imagenDocument.postMessage({
              kind: 'updateFailed',
              documentID: \(Self.jsonString(documentID)),
              revision: \(revision),
              status: 'failed',
              error: String(error),
              visibleDocumentID: state.visibleDocumentID,
              visibleGeneration: state.visibleGeneration
            });
          });
        })();
        """
    }

    private static func jsonString(_ value: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
        guard let string = String(data: data, encoding: .utf8) else {
            throw CocoaError(.formatting)
        }
        return string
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
