import Foundation

/// The native localization catalog owns every word rendered by the embedded
/// text surface. The browser receives one immutable vocabulary with the exact
/// document candidate instead of choosing a language of its own.
struct TextRendererVocabulary: Equatable {
    static let version = 1

    let taskMarkComplete: String
    let taskMarkIncomplete: String
    let imageUnavailable: String
    let diagramFailureTitle: String
    let diagramFailureMessage: String
    let diagramOpenSource: String
    let diagramShowSource: String
    let diagramTitle: String
    let diagramDescriptionBeautiful: String
    let diagramDescriptionOfficial: String
    let codeMirrorControlCharacter: String
    let codeMirrorSelectionDeleted: String
    let codeMirrorCurrentMatch: String
    let codeMirrorOnLine: String

    static func localized(
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> TextRendererVocabulary {
        func value(_ key: String) -> String {
            OneViewL10n.sourceString(key, preferredLanguages: preferredLanguages)
                ?? OneViewL10n.string(key)
        }

        return TextRendererVocabulary(
            taskMarkComplete: value("text.renderer.task.mark_complete"),
            taskMarkIncomplete: value("text.renderer.task.mark_incomplete"),
            imageUnavailable: value("text.renderer.image.unavailable"),
            diagramFailureTitle: value("text.renderer.diagram.failure.title"),
            diagramFailureMessage: value("text.renderer.diagram.failure.message"),
            diagramOpenSource: value("text.renderer.diagram.open_source"),
            diagramShowSource: value("text.renderer.diagram.show_source"),
            diagramTitle: value("text.renderer.diagram.title"),
            diagramDescriptionBeautiful: value(
                "text.renderer.diagram.description.beautiful"
            ),
            diagramDescriptionOfficial: value(
                "text.renderer.diagram.description.official"
            ),
            codeMirrorControlCharacter: value(
                "text.renderer.codemirror.control_character"
            ),
            codeMirrorSelectionDeleted: value(
                "text.renderer.codemirror.selection_deleted"
            ),
            codeMirrorCurrentMatch: value("text.renderer.codemirror.current_match"),
            codeMirrorOnLine: value("text.renderer.codemirror.on_line")
        )
    }

    var bridgePayload: [String: Any] {
        [
            "version": Self.version,
            "taskMarkComplete": taskMarkComplete,
            "taskMarkIncomplete": taskMarkIncomplete,
            "imageUnavailable": imageUnavailable,
            "diagramFailureTitle": diagramFailureTitle,
            "diagramFailureMessage": diagramFailureMessage,
            "diagramOpenSource": diagramOpenSource,
            "diagramShowSource": diagramShowSource,
            "diagramTitle": diagramTitle,
            "diagramDescriptionBeautiful": diagramDescriptionBeautiful,
            "diagramDescriptionOfficial": diagramDescriptionOfficial,
            "codeMirrorPhrases": [
                "Control character": codeMirrorControlCharacter,
                "Selection deleted": codeMirrorSelectionDeleted,
                "current match": codeMirrorCurrentMatch,
                "on line": codeMirrorOnLine,
            ],
        ]
    }
}
