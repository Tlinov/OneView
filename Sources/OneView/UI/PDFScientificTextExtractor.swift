import CoreGraphics
import Foundation
@preconcurrency import PDFKit

/// Cleans text copied from TeX-typeset and academic PDFs: expands typographic
/// presentation ligatures, heals soft hyphenation across wrapped prose lines,
/// and preserves real paragraph, list, and display-equation boundaries.
enum PDFScientificTextExtractor {
    private static let ligatureReplacements: [(String, String)] = [
        ("\u{FB03}", "ffi"),
        ("\u{FB04}", "ffl"),
        ("\u{FB00}", "ff"),
        ("\u{FB01}", "fi"),
        ("\u{FB02}", "fl"),
        ("\u{FB05}", "st"),
        ("\u{FB06}", "st"),
    ]

    private static let compoundPrefixesKeepingHyphen: Set<String> = [
        "по", "во", "ко", "из", "под",
        "self", "non", "pre", "post", "anti", "multi", "cross", "inter", "intra", "quasi", "semi", "co", "re",
    ]

    private static let compoundSuffixesKeepingHyphen: Set<String> = [
        "то", "либо", "нибудь", "таки", "ка",
    ]

    struct LineSample: Equatable {
        let text: String
        let pageIndex: Int
        let bounds: CGRect
    }

    @MainActor
    static func extractText(from selection: PDFSelection, in document: PDFDocument? = nil) -> String? {
        let rawLines = selection.selectionsByLine()
        guard !rawLines.isEmpty else {
            return selection.string.map(normalizeLigatures)
        }
        if rawLines.count == 1 {
            guard let text = rawLines[0].string ?? selection.string else { return nil }
            return normalizeLigatures(text)
        }

        var samples: [LineSample] = []
        samples.reserveCapacity(rawLines.count)
        for line in rawLines {
            guard let raw = line.string else { continue }
            let trimmedNewlines = raw.trimmingCharacters(in: .newlines)
            guard !trimmedNewlines.isEmpty else { continue }
            let page = line.pages.first
            let pageIndex = (page.flatMap { document?.index(for: $0) }) ?? 0
            let bounds = page.map { line.bounds(for: $0) } ?? .zero
            samples.append(LineSample(
                text: normalizeLigatures(trimmedNewlines),
                pageIndex: max(pageIndex, 0),
                bounds: bounds
            ))
        }
        guard !samples.isEmpty else {
            return selection.string.map(normalizeLigatures)
        }
        return assemble(lines: samples)
    }

    private struct ColumnMetrics {
        let leftMargin: CGFloat
        let rightMargin: CGFloat
        let columnSpan: CGFloat
    }

    static func assemble(lines: [LineSample]) -> String {
        guard let first = lines.first else { return "" }
        let normalizedFirst = normalizeLigatures(first.text)
        if lines.count == 1 {
            return normalizedFirst.replacingOccurrences(of: "\u{00AD}", with: "")
        }

        let validBounds = lines.map(\.bounds).filter { $0.width > 1 && $0.height > 1 }
        let leftMargin = validBounds.map(\.minX).min() ?? 0
        let rightMargin = validBounds.map(\.maxX).max() ?? 0
        let metrics = ColumnMetrics(
            leftMargin: leftMargin,
            rightMargin: rightMargin,
            columnSpan: max(rightMargin - leftMargin, 1)
        )

        var output = normalizedFirst.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        for index in 1 ..< lines.count {
            let prev = lines[index - 1]
            let next = lines[index]
            let nextTrimmed = normalizeLigatures(next.text)
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            guard !nextTrimmed.isEmpty else { continue }

            let join = joinKind(
                previous: prev,
                next: next,
                nextTrimmed: nextTrimmed,
                metrics: metrics
            )
            switch join {
            case .paragraphBreak:
                output = removeTrailingSoftHyphen(output) + "\n\n" + nextTrimmed
            case .lineBreak:
                output = removeTrailingSoftHyphen(output) + "\n" + nextTrimmed
            case .dehyphenate:
                output = dropTrailingHyphen(output) + nextTrimmed
            case .keepHyphen:
                output = removeTrailingSoftHyphen(output) + nextTrimmed
            case .space:
                output = removeTrailingSoftHyphen(output) + " " + nextTrimmed
            }
        }
        return output
    }

    static func normalizeLigatures(_ input: String) -> String {
        var result = input
        for (ligature, expansion) in ligatureReplacements where result.contains(ligature) {
            result = result.replacingOccurrences(of: ligature, with: expansion)
        }
        return result
    }

    private enum JoinKind {
        case paragraphBreak
        case lineBreak
        case dehyphenate
        case keepHyphen
        case space
    }

    private static func joinKind(
        previous: LineSample,
        next: LineSample,
        nextTrimmed: String,
        metrics: ColumnMetrics
    ) -> JoinKind {
        let prevTrimmed = previous.text.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        if startsListItemOrSection(nextTrimmed) {
            return .lineBreak
        }

        let hasGeometry = previous.bounds.height > 1 && next.bounds.height > 1 && metrics.columnSpan > 20
        if hasGeometry, previous.pageIndex == next.pageIndex {
            let lineHeight = max(min(previous.bounds.height, next.bounds.height), 8)
            // In PDF page coordinates Y increases upward, so previous.minY > next.maxY.
            let verticalGap = previous.bounds.minY - next.bounds.maxY
            if verticalGap > lineHeight * 0.72 {
                return .paragraphBreak
            }
            // Centered display equation or first-line paragraph indent after a short line.
            let nextIndent = next.bounds.minX - metrics.leftMargin
            let prevRightSlack = metrics.rightMargin - previous.bounds.maxX
            if nextIndent > lineHeight * 2.4 {
                return prevRightSlack > metrics.columnSpan * 0.18 ? .paragraphBreak : .lineBreak
            }
            if prevRightSlack > metrics.columnSpan * 0.25, endsSentence(prevTrimmed) {
                return .paragraphBreak
            }
        }

        if shouldDehyphenate(previousLine: prevTrimmed, nextLine: nextTrimmed) {
            return .dehyphenate
        }
        if hasAttachedTrailingHyphen(prevTrimmed) {
            return .keepHyphen
        }
        return .space
    }

    private static func hasAttachedTrailingHyphen(_ line: String) -> Bool {
        guard line.hasSuffix("-"), !line.hasSuffix("--"), !line.hasSuffix(" -") else {
            return false
        }
        guard let before = line.dropLast().unicodeScalars.last else { return false }
        return CharacterSet.letters.contains(before)
    }

    private static func shouldDehyphenate(previousLine: String, nextLine: String) -> Bool {
        if previousLine.hasSuffix("\u{00AD}") {
            return true
        }
        guard previousLine.hasSuffix("-"), !previousLine.hasSuffix("--"), !previousLine.hasSuffix(" -") else {
            return false
        }
        let stem = String(previousLine.dropLast())
        guard let lastBeforeHyphen = stem.unicodeScalars.last,
              CharacterSet.lowercaseLetters.contains(lastBeforeHyphen),
              let firstOfNext = nextLine.unicodeScalars.first,
              CharacterSet.lowercaseLetters.contains(firstOfNext)
        else {
            return false
        }

        let lastWordPrefix = stem
            .split(whereSeparator: { !$0.isLetter })
            .last
            .map { String($0).lowercased() } ?? ""
        let firstWordSuffix = nextLine
            .split(whereSeparator: { !$0.isLetter })
            .first
            .map { String($0).lowercased() } ?? ""

        if lastWordPrefix.count < 2 {
            return false
        }
        let isCompound = compoundPrefixesKeepingHyphen.contains(lastWordPrefix)
            || compoundSuffixesKeepingHyphen.contains(firstWordSuffix)
        return !isCompound
    }

    private static func startsListItemOrSection(_ line: String) -> Bool {
        let prefixes = ["• ", "◦ ", "– ", "— ", "- ", "* ", "§ ", "§\u{00A0}"]
        if prefixes.contains(where: { line.hasPrefix($0) }) { return true }
        return line.range(of: #"^(?:\(\d+\)|\d+[.)]|[IVXLCDM]+\.)\s"#, options: .regularExpression) != nil
    }

    private static func endsSentence(_ line: String) -> Bool {
        guard let last = line.last else { return false }
        return last == "." || last == "!" || last == "?" || last == ":"
    }

    private static func dropTrailingHyphen(_ text: String) -> String {
        if text.hasSuffix("\u{00AD}") || text.hasSuffix("-") {
            return String(text.dropLast())
        }
        return text
    }

    private static func removeTrailingSoftHyphen(_ text: String) -> String {
        text.hasSuffix("\u{00AD}") ? String(text.dropLast()) : text
    }
}
