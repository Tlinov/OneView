import Foundation

struct TextDocumentEdit {
    let range: NSRange
    let insert: String

    init?(message: [String: Any]) {
        guard let from = message["from"] as? Int, let end = message["to"] as? Int,
              from >= 0, end >= from, let insert = message["insert"] as? String else { return nil }
        range = NSRange(location: from, length: end - from)
        self.insert = insert
    }

    static func apply(_ edits: [Self], to source: String) -> String? {
        let text = source as NSString
        var previousEnd = 0
        for edit in edits {
            let end = NSMaxRange(edit.range)
            guard edit.range.location >= previousEnd, end <= text.length,
                  isScalarBoundary(edit.range.location, in: text), isScalarBoundary(end, in: text)
            else { return nil }
            previousEnd = end
        }
        let output = NSMutableString(string: source)
        for edit in edits.reversed() {
            output.replaceCharacters(in: edit.range, with: edit.insert)
        }
        return output as String
    }

    private static func isScalarBoundary(_ index: Int, in string: NSString) -> Bool {
        index == 0 || index == string.length || !(0xDC00 ... 0xDFFF).contains(string.character(at: index))
    }
}
