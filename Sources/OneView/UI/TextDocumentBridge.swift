import Foundation

enum TextDocumentBridge {
    static let protocolVersion = 9
    private static let diagnosticCodes: Set<String> = [
        "acknowledge_status_mismatch",
        "bridge_internal",
        "bridge_unavailable",
        "candidate_missing",
        "commit_candidate_mismatch",
        "commit_unacknowledged",
        "discard_status_mismatch",
        "finalize_status_mismatch",
        "install_in_progress",
        "install_missing",
        "install_status_mismatch",
        "installed_revision_changed",
        "invalid_vocabulary",
        "operation_unavailable",
        "prepare_status_mismatch",
        "protocol_mismatch",
        "rollback_failed",
        "rollback_status_mismatch",
        "runtime_failed",
        "runtime_initialization_failed",
        "shell_load_failed",
        "shell_navigation_failed",
        "shell_navigation_missing",
        "viewport_recovery_failed",
        "web_process_terminated",
    ]

    static func stableDiagnosticCode(_ candidate: String?) -> String {
        guard let candidate, diagnosticCodes.contains(candidate) else {
            return "bridge_internal"
        }
        return candidate
    }

    static let operationScript = """
    const bridge = window.OneViewDocumentBridge;
    const requestedOperation = operation;
    if (!bridge || bridge.version !== \(protocolVersion)) {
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
    if (!bridge || bridge.version !== \(protocolVersion) || typeof bridge.applyFormatting !== 'function') {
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
    let viewMode: TextDocumentViewMode
    let documentBaseURL: URL
    let resourceBaseURL: URL
    let isEditable: Bool
    let vocabulary: TextRendererVocabulary

    init(
        documentID: String,
        revision: Int,
        source: String,
        presentationProfile: TextDocumentPresentationProfile,
        viewMode: TextDocumentViewMode = .automatic,
        documentBaseURL: URL,
        resourceBaseURL: URL,
        isEditable: Bool,
        vocabulary: TextRendererVocabulary = .localized()
    ) {
        self.documentID = documentID
        self.revision = revision
        self.source = source
        self.presentationProfile = presentationProfile
        self.viewMode = viewMode
        self.documentBaseURL = documentBaseURL
        self.resourceBaseURL = resourceBaseURL
        self.isEditable = isEditable
        self.vocabulary = vocabulary
    }

    func arguments(for operation: String) -> [String: Any] {
        if operation == "prepareDocument" {
            return ["operation": operation, "payload": bridgePayload]
        }
        return ["operation": operation, "revision": revision]
    }

    var bridgePayload: [String: Any] {
        [
            "version": TextDocumentBridge.protocolVersion,
            "documentID": documentID,
            "revision": revision,
            "source": source,
            "presentationProfile": presentationProfile.bridgePayload,
            "viewMode": viewMode.rawValue,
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

enum TextDocumentBridgeError: LocalizedError, Equatable, PresentationDiagnosticCodeProviding {
    case failed(code: String)
    case invalidResponse
    case timedOut

    var errorDescription: String? {
        OneViewL10n.string("error.editor_start")
    }

    var presentationDiagnosticCode: String {
        switch self {
        case let .failed(code):
            TextDocumentBridge.stableDiagnosticCode(code)
        case .invalidResponse:
            "bridge_invalid_response"
        case .timedOut:
            "bridge_timed_out"
        }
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
