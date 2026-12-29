import CryptoKit
import Darwin
import Foundation

extension TextDocumentLoader {
    struct FileSnapshot: Equatable {
        let encoding: TextEncoding
        let fingerprint: String
        private(set) var targetURL: URL
        private let byteCount: Int
        private let contentHash: SHA256.Digest

        init(encoding: TextEncoding, snapshot: StableFileContentSnapshot) {
            self.encoding = encoding
            fingerprint = snapshot.fingerprint
            targetURL = snapshot.url
            byteCount = snapshot.data.count
            contentHash = SHA256.hash(data: snapshot.data)
        }

        mutating func move(to url: URL) {
            // A rename changes the path, not the bytes we have verified.
            targetURL = url.standardizedFileURL.resolvingSymlinksInPath()
        }

        func verifyContents(at target: URL) throws {
            guard target == targetURL else { throw TextDocumentPersistenceError.externalChange }
            if FileContentFingerprint.make(for: target) == fingerprint {
                return
            }

            // Finder and Launch Services can change ctime through extended
            // attributes alone. Keep the cheap metadata check for the common
            // case; when it differs, compare the exact, bounded original bytes.
            guard case let .snapshot(current)? = try? StableFileContentReader.readAttempt(
                target, expectedBytes: byteCount, maximumBytes: byteCount
            ), current.url == target,
            SHA256.hash(data: current.data) == contentHash,
            FileContentFingerprint.make(for: target) == current.fingerprint
            else { throw TextDocumentPersistenceError.externalChange }
        }
    }

    static func save(
        _ source: String,
        to url: URL,
        replacing expected: FileSnapshot
    ) async throws -> FileSnapshot {
        let target = url.standardizedFileURL.resolvingSymlinksInPath()
        let data = try expected.encoding.encode(source)
        var coordinationError: NSError?
        var saved: Result<FileSnapshot, Error>?
        // Independent OneView windows can resolve to the same file (e.g.
        // through a symlink). Coordinate their check and replacement together.
        NSFileCoordinator().coordinate(
            writingItemAt: target, options: .forReplacing, error: &coordinationError
        ) { coordinatedURL in
            saved = Result {
                guard coordinatedURL.standardizedFileURL == target else {
                    throw TextDocumentPersistenceError.externalChange
                }
                try stage(data, beside: target) { temporary in
                    try copyMetadata(from: target, to: temporary)
                    guard url.standardizedFileURL.resolvingSymlinksInPath() == target else {
                        throw TextDocumentPersistenceError.externalChange
                    }
                    try expected.verifyContents(at: target)
                    _ = try FileManager.default.replaceItemAt(target, withItemAt: temporary)
                }
                return try verifiedSnapshot(for: data, encoding: expected.encoding, at: target)
            }
        }
        if let coordinationError {
            throw coordinationError
        }
        guard let saved else { throw CocoaError(.fileWriteUnknown) }
        return try saved.get()
    }

    static func saveCopy(_ source: String, encoding: TextEncoding?, to url: URL) throws -> FileSnapshot {
        // A draft containing characters outside its original code page can
        // still be recovered as Unicode.
        let data: Data
        let copyEncoding: TextEncoding
        if let encoding, let encoded = try? encoding.encode(source) {
            data = encoded
            copyEncoding = encoding
        } else {
            data = Data(source.utf8)
            copyEncoding = .utf8(hasBOM: false)
        }
        try stage(data, beside: url) { temporary in
            guard renamex_np(temporary.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST {
                    throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: url])
                }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        return try verifiedSnapshot(for: data, encoding: copyEncoding, at: url)
    }

    private static func verifiedSnapshot(for data: Data, encoding: TextEncoding, at url: URL) throws -> FileSnapshot {
        // Pair the stamp with proven bytes, never with a pathname that another
        // writer could have replaced after our commit.
        guard case let .snapshot(written) = try StableFileContentReader.readAttempt(
            url, expectedBytes: data.count, maximumBytes: data.count
        ), written.url == url, written.data == data
        else { throw TextDocumentPersistenceError.externalChange }
        return FileSnapshot(encoding: encoding, snapshot: written)
    }

    private static func stage(_ data: Data, beside target: URL, commit: (URL) throws -> Void) throws {
        let temporary = target.deletingLastPathComponent()
            .appendingPathComponent(".oneview-text-\(UUID().uuidString).tmp")
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { try? FileManager.default.removeItem(at: temporary) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        try commit(temporary)
    }

    private static func copyMetadata(from source: URL, to target: URL) throws {
        let result = copyfile(source.path, target.path, nil, copyfile_flags_t(COPYFILE_XATTR))
        guard result == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        if let permissions = attributes[.posixPermissions] as? NSNumber {
            try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.path)
        }
    }
}

enum TextDocumentPersistenceError: LocalizedError {
    case externalChange
    case missingFileSnapshot

    var errorDescription: String? {
        switch self {
        case .externalChange:
            OneViewL10n.string("error.file_changed_save")
        case .missingFileSnapshot:
            OneViewL10n.string("error.file_unverified_save")
        }
    }
}
