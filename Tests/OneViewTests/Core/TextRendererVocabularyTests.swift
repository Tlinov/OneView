import Foundation
@testable import OneView
import Testing

struct TextRendererVocabularyTests {
    @Test func swiftLocalizationOwnsEnglishAndRussianRendererWords() throws {
        let english = TextRendererVocabulary.localized(preferredLanguages: ["en-US"])
        let russian = TextRendererVocabulary.localized(preferredLanguages: ["ru-RU"])

        #expect(english.diagramTitle == "Mermaid diagram")
        #expect(russian.diagramTitle == "Диаграмма Mermaid")
        #expect(english.imageUnavailable != russian.imageUnavailable)
        #expect(english.bridgePayload["version"] as? Int == TextRendererVocabulary.version)

        let phrases = try #require(
            russian.bridgePayload["codeMirrorPhrases"] as? [String: String]
        )
        #expect(phrases["Control character"] == "Управляющий символ")
        #expect(phrases["Selection deleted"] == "Выделение удалено")
        #expect(phrases["current match"] == "Текущее совпадение")
        #expect(phrases["on line"] == "в строке")
    }

    @Test func documentPayloadCarriesTheCandidateVocabulary() throws {
        let vocabulary = TextRendererVocabulary.localized(preferredLanguages: ["ru"])
        let document = try TextDocumentBridgeDocument(
            documentID: "localized-document",
            revision: 1,
            source: "текст",
            presentationProfile: .markdown,
            documentBaseURL: URL(fileURLWithPath: "/tmp"),
            resourceBaseURL: #require(
                URL(string: "oneview-document://resource/localized-document/")
            ),
            isEditable: true,
            vocabulary: vocabulary
        )

        let payload = try #require(document.bridgePayload["vocabulary"] as? [String: Any])
        #expect(payload["diagramFailureTitle"] as? String == vocabulary.diagramFailureTitle)
        #expect(payload["taskMarkComplete"] as? String == vocabulary.taskMarkComplete)
    }
}
