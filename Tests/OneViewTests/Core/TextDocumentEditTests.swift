import Foundation
@testable import OneView
import Testing

@MainActor
struct TextDocumentEditTests {
    private func document(_ source: String) -> EditableTextDocument {
        EditableTextDocument(url: URL(fileURLWithPath: "/tmp/edits.txt"), format: .source(.plain), source: source)
    }

    private func apply(_ model: EditableTextDocument, _ raw: [[String: Any]], composing: Bool) -> Bool {
        guard let edits = TextDocumentEdit.decode(raw) else { return false }
        return model.apply(edits, composing: composing)
    }

    @Test func rangesUseOriginalUTF16CoordinatesAndSnapshotsStayImmutable() async {
        let model = document("a😀é\r\nаб")
        await model.prepareForEditing()
        let initial = model.source
        #expect(apply(model, [
            ["from": 0, "to": 1, "insert": "hello"],
            ["from": 3, "to": 4, "insert": "e\u{301}"],
            ["from": 6, "to": 8, "insert": "東京"],
        ], composing: true))
        let first = model.source
        #expect(first.utf8.elementsEqual("hello😀e\u{301}\r\n東京".utf8))
        #expect(model.sourceRevision == 1)
        #expect(apply(model, [["from": 5, "to": 7, "insert": "!"]], composing: false))
        #expect(model.source.utf8.elementsEqual("hello!e\u{301}\r\n東京".utf8))
        #expect(initial == "a😀é\r\nаб")
        #expect(first == "hello😀é\r\n東京")
        #expect(model.sourceRevision == 2)
        #expect(model.isModified)
    }

    @Test func invalidTransactionsAreAtomicEvenAfterTheFirstEdit() {
        let model = document("ab😀cd")
        #expect(apply(model, [["from": 0, "to": 1, "insert": "x"]], composing: false))
        for (from, end) in [(-1, 0), (1, 0), (0, 2), (3, 4), (2, 3), (6, Int.max)] {
            #expect(!apply(model, [
                ["from": 0, "to": 1, "insert": "y"],
                ["from": from, "to": end, "insert": "z"],
            ], composing: false))
            #expect(model.sourceRevision == 1)
        }
        #expect(apply(model, [["from": 6, "to": 6, "insert": "!"]], composing: false))
        #expect(model.source == "xb😀cd!")
    }

    @Test func wordCountTracksJoinsSplitsAndMultiRangeEdits() {
        let model = document("Heading\nBold italic")
        #expect(model.wordCount == 3)
        #expect(apply(model, [
            ["from": 7, "to": 8, "insert": ""],
            ["from": 12, "to": 13, "insert": "\u{a0}🙂\t"],
        ], composing: false))
        #expect(model.source == "HeadingBold\u{a0}🙂\titalic")
        #expect(model.wordCount == 3)
        #expect(apply(model, [["from": 11, "to": 12, "insert": ""]], composing: false))
        #expect(model.wordCount == 2)
        #expect(apply(model, [["from": 1, "to": 1, "insert": "\r\n"]], composing: false))
        #expect(model.wordCount == 3)
        model.replaceSource("  \n\t")
        #expect(model.wordCount == 0)
    }

    @Test func onlyByteIdenticalReplacementsAreNoOps() {
        let model = document("é")
        #expect(!model.replaceSource("é"))
        #expect(apply(model, [["from": 0, "to": 1, "insert": "é"]], composing: false))
        #expect(model.saveState == .saved)
        #expect(apply(model, [["from": 0, "to": 1, "insert": "e\u{301}"]], composing: false))
        #expect(model.source.utf8.elementsEqual("e\u{301}".utf8))
        #expect(model.isModified)
        model.replaceSource("external")
        #expect(apply(model, [["from": 0, "to": 2, "insert": "in"]], composing: false))
        #expect(model.source == "internal")
    }
}
