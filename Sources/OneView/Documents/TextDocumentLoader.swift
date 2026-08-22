import Darwin
import Foundation

enum TextDocumentLoader {
    typealias DataReader = @Sendable (_ url: URL) async throws -> Data
    typealias SourceDecoder = @Sendable (_ data: Data) throws -> String

    struct LoadedDocument: Equatable {
        let format: TextDocumentFormat
        let source: String
        let fileSnapshot: FileSnapshot
    }

    struct FileSnapshot: Equatable {
        let encoding: TextEncoding
        let fingerprint: String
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

    static func load(
        _ url: URL,
        readData: @escaping DataReader = Self.readData,
        decodeSource: @escaping SourceDecoder = Self.decode
    ) async throws -> (TextDocumentFormat, String) {
        try Task.checkCancellation()
        guard let format = TextDocumentFormat.detect(url) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }

        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let data = try await readData(url)
            try Task.checkCancellation()
            let source = try decodeSource(data)
            try Task.checkCancellation()
            return source
        }

        let source = try await withTaskCancellationHandler {
            let source = try await worker.value
            try Task.checkCancellation()
            return source
        } onCancel: {
            worker.cancel()
        }
        return (format, source)
    }

    static func loadDocument(
        _ url: URL,
        priority: TaskPriority = Task.currentPriority,
        readData: @escaping DataReader = Self.readData,
        decodeText: @escaping @Sendable (Data) throws -> DecodedText = Self.decodedText
    ) async throws -> LoadedDocument {
        try await PresentationInstrumentation.measure("PrepareSource") {
            try Task.checkCancellation()
            guard let format = TextDocumentFormat.detect(url) else {
                throw CocoaError(.fileReadUnsupportedScheme)
            }

            let worker = Task.detached(priority: priority) {
                try Task.checkCancellation()
                let fingerprint = FileContentFingerprint.make(for: url)
                let data = try await readData(url)
                try Task.checkCancellation()
                let decoded = try decodeText(data)
                try Task.checkCancellation()
                guard fingerprint == FileContentFingerprint.make(for: url) else {
                    throw TextDocumentPersistenceError.changedDuringRead
                }
                return LoadedDocument(
                    format: format,
                    source: decoded.source,
                    fileSnapshot: FileSnapshot(
                        encoding: decoded.encoding,
                        fingerprint: fingerprint
                    )
                )
            }

            return try await withTaskCancellationHandler {
                let loaded = try await worker.value
                try Task.checkCancellation()
                return loaded
            } onCancel: {
                worker.cancel()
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

        if let utf8 = try? decode(data, as: .utf8(hasBOM: false), stringEncoding: .utf8) {
            return utf8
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

        if let legacy = legacyDecodedText(from: data) {
            return legacy
        }

        throw CocoaError(.fileReadInapplicableStringEncoding)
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

    static func save(
        _ source: String,
        to url: URL,
        replacing expected: FileSnapshot
    ) async throws -> FileSnapshot {
        let targetURL = url.resolvingSymlinksInPath()
        guard FileContentFingerprint.make(for: targetURL) == expected.fingerprint else {
            throw TextDocumentPersistenceError.externalChange
        }
        try write(
            expected.encoding.encode(source),
            replacing: targetURL,
            preservingMetadataFrom: targetURL
        )
        return FileSnapshot(
            encoding: expected.encoding,
            fingerprint: FileContentFingerprint.make(for: targetURL)
        )
    }

    private static func readData(_ url: URL) async throws -> Data {
        try Data(contentsOf: url, options: [.mappedIfSafe])
    }

    private static func decode(_ data: Data) throws -> String {
        try decodedText(from: data).source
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

    private static func write(
        _ data: Data,
        replacing targetURL: URL,
        preservingMetadataFrom existingURL: URL
    ) throws {
        let directory = targetURL.deletingLastPathComponent()
        let temporaryURL = directory
            .appendingPathComponent(".oneview-text-\(UUID().uuidString).tmp")
        let fileManager = FileManager.default
        var wroteTemporaryFile = false

        defer {
            if wroteTemporaryFile {
                try? fileManager.removeItem(at: temporaryURL)
            }
        }

        try data.write(to: temporaryURL, options: [])
        wroteTemporaryFile = true

        if fileManager.fileExists(atPath: existingURL.path) {
            try copyExtendedAttributes(from: existingURL, to: temporaryURL)
            try copyPOSIXPermissions(from: existingURL, to: temporaryURL)
            _ = try fileManager.replaceItemAt(
                targetURL,
                withItemAt: temporaryURL,
                backupItemName: nil,
                options: []
            )
            wroteTemporaryFile = false
        } else {
            try fileManager.moveItem(at: temporaryURL, to: targetURL)
            wroteTemporaryFile = false
        }
    }

    private static func copyExtendedAttributes(from sourceURL: URL, to targetURL: URL) throws {
        let result = copyfile(sourceURL.path, targetURL.path, nil, copyfile_flags_t(COPYFILE_XATTR))
        guard result == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func copyPOSIXPermissions(from sourceURL: URL, to targetURL: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
        guard let permissions = attributes[.posixPermissions] as? NSNumber else { return }
        try FileManager.default.setAttributes(
            [.posixPermissions: permissions],
            ofItemAtPath: targetURL.path
        )
    }
}

enum TextDocumentPersistenceError: LocalizedError {
    case changedDuringRead
    case externalChange
    case missingFileSnapshot

    var errorDescription: String? {
        switch self {
        case .changedDuringRead:
            "Файл изменился во время открытия"
        case .externalChange:
            "Файл изменён другой программой; сохранение отменено"
        case .missingFileSnapshot:
            "Документ не имеет подтверждённой версии файла; сохранение отменено"
        }
    }
}
