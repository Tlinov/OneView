import Foundation

enum TextDocumentLoader {
    typealias SourceReader = StableSourcePreparation.SourceReader

    struct LoadedDocument: Equatable {
        let format: TextDocumentFormat
        let source: String
        let fileSnapshot: FileSnapshot
    }

    struct DecodedText: Equatable {
        let source: String
        let encoding: TextEncoding
    }

    enum TextEncoding: Equatable {
        case utf8(hasBOM: Bool)
        case utf16LittleEndian(hasBOM: Bool)
        case utf16BigEndian(hasBOM: Bool)
        case other(String.Encoding)

        func encode(_ source: String) throws -> Data {
            switch self {
            case let .utf8(hasBOM):
                var data = Data()
                if hasBOM {
                    data.append(contentsOf: [0xEF, 0xBB, 0xBF])
                }
                data.append(contentsOf: source.utf8)
                return data
            case let .utf16LittleEndian(hasBOM):
                var data = Data()
                if hasBOM {
                    data.append(contentsOf: [0xFF, 0xFE])
                }
                guard let encoded = source.data(using: .utf16LittleEndian) else {
                    throw CocoaError(.fileWriteInapplicableStringEncoding)
                }
                data.append(encoded)
                return data
            case let .utf16BigEndian(hasBOM):
                var data = Data()
                if hasBOM {
                    data.append(contentsOf: [0xFE, 0xFF])
                }
                guard let encoded = source.data(using: .utf16BigEndian) else {
                    throw CocoaError(.fileWriteInapplicableStringEncoding)
                }
                data.append(encoded)
                return data
            case let .other(encoding):
                guard let encoded = source.data(using: encoding) else {
                    throw CocoaError(.fileWriteInapplicableStringEncoding)
                }
                return encoded
            }
        }
    }

    static func decodedText(from data: Data) throws -> DecodedText {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return try decode(
                Data(data.dropFirst(3)),
                as: .utf8(hasBOM: true),
                stringEncoding: .utf8
            )
        }

        if data.starts(with: [0xFF, 0xFE]) {
            return try decode(
                Data(data.dropFirst(2)),
                as: .utf16LittleEndian(hasBOM: true),
                stringEncoding: .utf16LittleEndian
            )
        }

        if data.starts(with: [0xFE, 0xFF]) {
            return try decode(
                Data(data.dropFirst(2)),
                as: .utf16BigEndian(hasBOM: true),
                stringEncoding: .utf16BigEndian
            )
        }

        if looksLikeUTF16(data, littleEndian: true) {
            if let utf16 = try? decode(
                data,
                as: .utf16LittleEndian(hasBOM: false),
                stringEncoding: .utf16LittleEndian
            ) {
                return utf16
            }
        }

        if looksLikeUTF16(data, littleEndian: false) {
            if let utf16 = try? decode(
                data,
                as: .utf16BigEndian(hasBOM: false),
                stringEncoding: .utf16BigEndian
            ) {
                return utf16
            }
        }

        if let utf8 = try? decode(data, as: .utf8(hasBOM: false), stringEncoding: .utf8) {
            return utf8
        }

        if let legacy = legacyDecodedText(from: data) {
            return legacy
        }

        throw CocoaError(.fileReadInapplicableStringEncoding)
    }

    /// Runtime classification inspects only a bounded prefix. Exact reversible
    /// decoding proves text; a truncated prefix may drop at most one trailing
    /// UTF-8 scalar (or UTF-16 code unit) before asking the same decoder again.
    static func hasReversibleTextEvidence(
        in prefix: Data,
        mayEndMidCharacter: Bool
    ) -> Bool {
        if (try? decodedText(from: prefix)) != nil { return true }
        guard mayEndMidCharacter, !prefix.isEmpty else { return false }
        return (1 ... min(3, prefix.count)).contains { suffixByteCount in
            (try? decodedText(from: prefix.dropLast(suffixByteCount))) != nil
        }
    }

    static func isReadableProse(_ source: String) -> Bool {
        source.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 0x09, 0x0A, 0x0D: true
            case 0 ..< 0x20, 0x7F ... 0x9F: false
            default: true
            }
        }
    }

    static func recognizesUnclassifiedText(_ prefix: Data, truncated: Bool) -> Bool {
        if prefix.isEmpty { return true }
        if prefix.starts(with: Data(#"{\rtf"#.utf8)) { return false }
        let maximumTrim = truncated ? min(3, prefix.count - 1) : 0
        for trim in 0 ... maximumTrim {
            if let decoded = try? decodedText(from: prefix.dropLast(trim)), isReadableProse(decoded.source) {
                return true
            }
        }
        return false
    }

    /// Однобайтовые кодировки принимаются по тому же инварианту, что и UTF:
    /// только когда байты восстановимы один в один. Управляющие байты, кроме
    /// табуляции и переводов строки, оставляют файл бинарным, а кандидаты
    /// ограничены кодировками с незанятыми байтами — покрывающие все 256
    /// значений (latin1, macOSRoman) превращали бы любой мусор в «текст».
    private static let legacyEncodingCandidates: [String.Encoding] = [
        .windowsCP1251,
        .windowsCP1252,
    ]

    private static func legacyDecodedText(from data: Data) -> DecodedText? {
        let isControlByte: (UInt8) -> Bool = { byte in
            (byte < 0x20 && byte != 0x09 && byte != 0x0A && byte != 0x0D) || byte == 0x7F
        }
        guard !data.isEmpty, !data.contains(where: isControlByte) else { return nil }

        var converted: NSString?
        var usedLossyConversion: ObjCBool = false
        let rawEncoding = NSString.stringEncoding(
            for: data,
            encodingOptions: [
                .suggestedEncodingsKey: legacyEncodingCandidates.map(\.rawValue),
                .useOnlySuggestedEncodingsKey: true,
                .allowLossyKey: false,
            ],
            convertedString: &converted,
            usedLossyConversion: &usedLossyConversion
        )
        guard rawEncoding != 0, !usedLossyConversion.boolValue else { return nil }
        let encoding = String.Encoding(rawValue: rawEncoding)
        return try? decode(data, as: .other(encoding), stringEncoding: encoding)
    }

    private static func decode(
        _ data: Data,
        as encoding: TextEncoding,
        stringEncoding: String.Encoding
    ) throws -> DecodedText {
        try Task.checkCancellation()
        guard let source = String(data: data, encoding: stringEncoding) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        guard try encoding.encode(source).suffix(data.count) == data else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return DecodedText(source: source, encoding: encoding)
    }

    private static func looksLikeUTF16(_ data: Data, littleEndian: Bool) -> Bool {
        guard data.count >= 2, data.count.isMultiple(of: 2) else { return false }

        var expectedZeroBytes = 0
        var unexpectedZeroBytes = 0
        for index in data.indices {
            guard data[index] == 0 else { continue }
            let isExpectedPosition = (index.isMultiple(of: 2) && !littleEndian)
                || (!index.isMultiple(of: 2) && littleEndian)
            if isExpectedPosition {
                expectedZeroBytes += 1
            } else {
                unexpectedZeroBytes += 1
            }
        }

        return expectedZeroBytes > max(1, data.count / 8)
            && expectedZeroBytes >= unexpectedZeroBytes * 4
    }
}
