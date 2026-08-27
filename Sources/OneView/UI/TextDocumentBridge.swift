import Foundation

enum TextDocumentBridge {
    static let protocolVersion = 6
    static let operationScript = """
    const bridge = window.OneViewDocumentBridge;
    const requestedOperation = operation;
    if (!bridge || bridge.version !== 6) {
      return { ok: false, errorCode: 'protocol_mismatch' };
    }
    const method = bridge[requestedOperation];
    if (typeof method !== 'function') {
      return { ok: false, errorCode: 'operation_unavailable' };
    }
    try {
      const result = requestedOperation === 'prepareDocument'
        ? await method(payload)
        : await method(revision);
      return { ok: true, result };
    } catch (error) {
      return {
        ok: false,
        errorCode: typeof error?.code === 'string' ? error.code : 'bridge_internal'
      };
    }
    """

    static let formattingScript = """
    const bridge = window.OneViewDocumentBridge;
    if (!bridge || bridge.version !== 6 || typeof bridge.applyFormatting !== 'function') {
      return { ok: false, errorCode: 'protocol_mismatch' };
    }
    try {
      return { ok: true, result: bridge.applyFormatting(command, documentID) };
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
    let vocabulary: TextRendererVocabulary

    init(
        documentID: String,
        revision: Int,
        source: String,
        presentationProfile: TextDocumentPresentationProfile,
        documentBaseURL: URL,
        resourceBaseURL: URL,
        isEditable: Bool,
        vocabulary: TextRendererVocabulary = .localized()
    ) {
        self.documentID = documentID
        self.revision = revision
        self.source = source
        self.presentationProfile = presentationProfile
        self.documentBaseURL = documentBaseURL
        self.resourceBaseURL = resourceBaseURL
        self.isEditable = isEditable
        self.vocabulary = vocabulary
    }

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
            "vocabulary": vocabulary.bridgePayload,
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
