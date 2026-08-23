import Foundation

enum TextDocumentBridge {
    static let protocolVersion = 6
    static let operationScript = """
    const bridge = window.OneViewDocumentBridge;
    const operation = arguments.operation;
    if (!bridge || bridge.version !== 6) {
      return { ok: false, errorCode: 'protocol_mismatch' };
    }
    const method = bridge[operation];
    if (typeof method !== 'function') {
      return { ok: false, errorCode: 'operation_unavailable' };
    }
    try {
      const result = operation === 'prepareDocument'
        ? await method(arguments.payload)
        : await method(arguments.revision);
      return { ok: true, result };
    } catch (error) {
      return {
        ok: false,
        errorCode: typeof error?.code === 'string' ? error.code : 'bridge_internal'
      };
    }
    """
}

struct TextDocumentBridgeDocument {
    let documentID: String
    let revision: Int
    let source: String
    let presentationProfile: TextDocumentPresentationProfile
    let documentBaseURL: URL
    let resourceBaseURL: URL
    let isEditable: Bool

    var bridgePayload: [String: Any] {
        [
            "version": TextDocumentBridge.protocolVersion,
            "documentID": documentID,
            "revision": revision,
            "source": source,
            "presentationProfile": presentationProfile.bridgePayload,
            "documentBaseURL": documentBaseURL.absoluteString,
            "resourceBaseURL": resourceBaseURL.absoluteString,
            "isEditable": isEditable,
        ]
    }
}

struct TextDocumentBridgeReceipt: Equatable {
    let status: String
    let visibleDocumentID: String
    let visibleGeneration: Int
}

enum TextDocumentBridgeError: LocalizedError, Equatable {
    case failed(code: String)
    case invalidResponse
    case timedOut

    var errorDescription: String? {
        OneViewL10n.string("error.editor_start")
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
