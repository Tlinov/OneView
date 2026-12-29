import Foundation

struct TextDocumentEdit: Codable {
    let range: NSRange
    let insert: String

    static func decode(_ messages: [[String: Any]]) -> [Self]? {
        var edits: [Self] = []
        edits.reserveCapacity(messages.count)
        for message in messages {
            guard let edit = Self(message: message) else { return nil }
            edits.append(edit)
        }
        return edits
    }

    private init?(message: [String: Any]) {
        guard let from = message["from"] as? Int, let end = message["to"] as? Int,
              from >= 0, end >= from, let insert = message["insert"] as? String else { return nil }
        range = NSRange(location: from, length: end - from)
        self.insert = insert
    }

    enum Outcome {
        case invalid, unchanged, changed
    }

    /// The bridge uses offsets in the original UTF-16 document. Validate the
    /// entire transaction before touching storage, then apply from the end.
    static func apply(_ edits: [Self], to text: NSMutableString, wordCount: inout Int?) -> Outcome {
        var previousEnd = 0
        var changed = false
        for edit in edits {
            let end = NSMaxRange(edit.range)
            guard edit.range.location >= previousEnd, end <= text.length,
                  isScalarBoundary(edit.range.location, in: text), isScalarBoundary(end, in: text)
            else { return .invalid }
            previousEnd = end
            if !changed {
                changed = edit.range.length != edit.insert.utf16.count
                    || !text.substring(with: edit.range).utf8.elementsEqual(edit.insert.utf8)
            }
        }
        guard changed else { return .unchanged }
        for edit in edits.reversed() {
            if let count = wordCount {
                wordCount = count + edit.wordCountDelta(in: text)
            }
            text.replaceCharacters(in: edit.range, with: edit.insert)
        }
        return .changed
    }

    /// A word starts at a non-whitespace scalar preceded by whitespace or the
    /// start of the document. Only the replacement and its right neighbor can
    /// change that condition. All Unicode whitespace fits in one UTF-16 unit.
    private func wordCountDelta(in text: NSString) -> Int {
        func isWord(at index: Int) -> Bool {
            guard index >= 0, index < text.length else { return false }
            return Unicode.Scalar(text.character(at: index))?.properties.isWhitespace != true
        }
        let left = isWord(at: range.location - 1)
        let right = isWord(at: NSMaxRange(range))
        let removed = range.length == 0 ? "" : text.substring(with: range)
        return Self.countWords(in: insert, left: left, right: right)
            - Self.countWords(in: removed, left: left, right: right)
    }

    static func countWords(in source: String, left: Bool = false, right: Bool = false) -> Int {
        var inside = left
        var count = 0
        for scalar in source.unicodeScalars {
            let word = !scalar.properties.isWhitespace
            if !inside, word { count += 1 }
            inside = word
        }
        return count + (!inside && right ? 1 : 0)
    }

    private static func isScalarBoundary(_ index: Int, in string: NSString) -> Bool {
        index == 0 || index == string.length || !(0xDC00 ... 0xDFFF).contains(string.character(at: index))
    }
}
