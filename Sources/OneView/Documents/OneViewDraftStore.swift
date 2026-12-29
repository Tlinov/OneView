import CryptoKit
import Foundation
import SQLite3

/// A host opts into durable recovery by keeping one store per local profile.
/// Each editing session owns an independent id even if the URL is shared.
public actor OneViewDraftStore {
    public struct Draft: Identifiable, Sendable {
        public let id: UUID
        public let revision: Int
        public let originalURL: URL
        public let source: String
        fileprivate let scope: URL
        fileprivate let originalFingerprint: String?
        fileprivate let encoding: TextDocumentLoader.TextEncoding?
    }

    public enum OriginalStatus: Sendable {
        case unchanged, changedOrMissing, alreadySaved, unknown
    }

    public func originalStatus(of draft: Draft) -> OriginalStatus {
        guard draft.scope == directory else { return .unknown }
        let url = draft.originalURL
        if let fingerprint = draft.originalFingerprint, FileContentFingerprint.make(for: url) == fingerprint {
            return .unchanged
        }
        if let bytes = try? StableFileContentReader.regularFileSize(url),
           bytes <= draft.source.utf8.count * 2 + 4,
           let expected = try? (draft.encoding ?? .utf8(hasBOM: false)).encode(draft.source),
           expected.count == bytes,
           case let .snapshot(snapshot)? = try? StableFileContentReader.readAttempt(
               url, expectedBytes: bytes, maximumBytes: bytes
           ), expected == snapshot.data { return .alreadySaved }
        return draft.originalFingerprint == nil ? .unknown : .changedOrMissing
    }

    private let directory: URL
    private var connection: DraftDatabase?
    private var owners: [UUID: DraftLease] = [:]

    public init(directory: URL, profileID: String) {
        let scope = SHA256.hash(data: Data(profileID.utf8)).map { String(format: "%02x", $0) }.joined()
        self.directory = directory.appendingPathComponent(scope, isDirectory: true)
    }

    /// The caller can enumerate drafts before opening any document, including a
    /// document that has moved or vanished since its last edit.
    public func pendingDrafts() throws -> [Draft] {
        let database = try database()
        var drafts: [Draft] = []
        for id in try database.keys() {
            if let draft = try read(id, from: database) {
                drafts.append(draft)
            }
        }
        return drafts
    }

    /// Only offer orphaned drafts. A crash after replacement but before
    /// cleanup must not bring back the document that was already saved.
    public struct Recovery: Sendable {
        public let drafts: [Draft]
        public let unreadableCount: Int
    }

    public func interruptedDrafts() throws -> [Draft] {
        let report = try recovery()
        if report.unreadableCount > 0, report.drafts.isEmpty { throw CocoaError(.fileReadCorruptFile) }
        return report.drafts
    }

    public func recovery() throws -> Recovery {
        let database = try database()
        var result: [Draft] = []
        var unreadable = 0
        for id in try database.keys() where owners[id] == nil {
            guard let lease = try DraftLease(directory, id) else { continue }
            defer { withExtendedLifetime(lease) {} }
            let draft: Draft
            do {
                guard let snapshot = try read(id, from: database) else { continue }
                draft = snapshot
            } catch {
                unreadable += 1
                continue
            }
            if originalStatus(of: draft) == .alreadySaved {
                try remove(id: draft.id, through: draft.revision)
            } else {
                result.append(draft)
            }
        }
        return Recovery(drafts: result, unreadableCount: unreadable)
    }

    /// Never overwrite an existing destination. The exact revision is removed
    /// only after the written bytes have been verified.
    public func saveCopy(of draft: Draft, to url: URL) throws {
        guard draft.scope == directory, url.isFileURL,
              url.standardizedFileURL.resolvingSymlinksInPath() !=
              draft.originalURL.standardizedFileURL.resolvingSymlinksInPath()
        else { throw CocoaError(.fileWriteInvalidFileName) }
        _ = try TextDocumentLoader.saveCopy(draft.source, encoding: draft.encoding, to: url.standardizedFileURL)
        try removeIfDetached(draft, exporting: true)
    }

    public func discard(_ draft: Draft) throws {
        guard draft.scope == directory else { throw CocoaError(.fileWriteNoPermission) }
        try removeIfDetached(draft, exporting: false)
    }

    private func removeIfDetached(_ draft: Draft, exporting: Bool) throws {
        let database = try database()
        guard owners[draft.id] == nil, let lease = try DraftLease(directory, draft.id) else {
            if exporting { return }
            if try read(draft.id, from: database)?.revision != draft.revision { return }
            throw CocoaError(.fileWriteNoPermission)
        }
        try withExtendedLifetime(lease) { try remove(id: draft.id, through: draft.revision) }
    }

    private func database() throws -> DraftDatabase {
        if let connection { return connection }
        let database = try DraftDatabase(directory: directory)
        connection = database
        return database
    }

    struct Transaction: Codable {
        let url: URL
        let baseline: String?
        let edits: [TextDocumentEdit]
        let fingerprint: String?
        let encoding: DraftEncoding?
    }

    func detach(_ id: UUID) {
        owners[id] = nil
    }

    func append(_ change: Transaction, id: UUID, revision: Int) throws {
        let data = try JSONEncoder().encode(change)
        let database = try database()
        if owners[id] == nil {
            guard let lease = try DraftLease(directory, id) else { throw CocoaError(.fileWriteNoPermission) }
            owners[id] = lease
        }
        try database.write(data, id: id, revision: revision, checkpoint: change.baseline != nil)
    }

    func remove(id: UUID, through revision: Int) throws {
        if try database().remove(id: id, through: revision) { owners[id] = nil }
    }

    private func read(_ id: UUID, from database: DraftDatabase) throws -> Draft? {
        var buffer: NSMutableString?
        var latest: Transaction?
        var revision = 0
        var words: Int?
        try database.read(id: id) { number, data in
            let change = try JSONDecoder().decode(Transaction.self, from: data)
            if let baseline = change.baseline {
                buffer = NSMutableString(string: baseline)
            } else if number != revision + 1 {
                throw CocoaError(.fileReadCorruptFile)
            }
            guard let buffer, change.edits.allSatisfy({
                $0.range.location >= 0 && $0.range.length >= 0 &&
                    $0.range.location <= Int.max - $0.range.length
            }), TextDocumentEdit.apply(change.edits, to: buffer, wordCount: &words) != .invalid
            else { throw CocoaError(.fileReadCorruptFile) }
            latest = change
            revision = number
        }
        guard let buffer, let latest else { return nil }
        return Draft(id: id, revision: revision, originalURL: latest.url, source: buffer as String, scope: directory,
                     originalFingerprint: latest.fingerprint, encoding: latest.encoding?.value)
    }
}

/// The OS releases this lock even when the editor process crashes. A separate
/// store or process can read a live revision but cannot remove its base.
private final class DraftLease {
    private let descriptor: Int32
    private let url: URL

    init?(_ directory: URL, _ id: UUID) throws {
        url = directory.appendingPathComponent(id.uuidString + ".lock")
        descriptor = Darwin.open(url.path, O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
        if descriptor < 0 {
            if errno == EWOULDBLOCK { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    deinit {
        guard descriptor >= 0 else { return }
        _ = unlink(url.path)
        _ = Darwin.close(descriptor)
    }
}

enum DraftEncoding: Codable {
    case utf8(Bool), little(Bool), big(Bool), legacy(UInt)

    init(_ encoding: TextDocumentLoader.TextEncoding) {
        switch encoding {
        case let .utf8(bom): self = .utf8(bom)
        case let .utf16LittleEndian(bom): self = .little(bom)
        case let .utf16BigEndian(bom): self = .big(bom)
        case let .other(code): self = .legacy(code.rawValue)
        }
    }

    var value: TextDocumentLoader.TextEncoding {
        switch self {
        case let .utf8(bom): .utf8(hasBOM: bom)
        case let .little(bom): .utf16LittleEndian(hasBOM: bom)
        case let .big(bom): .utf16BigEndian(hasBOM: bom)
        case let .legacy(code): .other(String.Encoding(rawValue: code))
        }
    }
}

/// Used only by the store actor. A complete SQLite transaction is the durable
/// boundary. An interrupted append leaves the previous committed revision intact.
private final class DraftDatabase {
    private let database: OpaquePointer

    init(directory: URL) throws {
        guard directory.isFileURL else { throw CocoaError(.fileWriteInvalidFileName) }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let attrs = try manager.attributesOfItem(atPath: directory.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
              attrs[.ownerAccountID] as? UInt32 == getuid()
        else { throw CocoaError(.fileWriteNoPermission) }
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        // macOS exposes temporary and per-user directories through /var and /tmp
        // aliases. Resolve the verified parent only, never the database leaf.
        guard let physicalPath = realpath(directory.path, nil) else { throw CocoaError(.fileWriteUnknown) }
        defer { free(physicalPath) }
        let file = URL(fileURLWithFileSystemRepresentation: physicalPath, isDirectory: true, relativeTo: nil)
            .appendingPathComponent("drafts.sqlite")
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(file.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw CocoaError(.fileWriteUnknown)
        }
        database = handle
        sqlite3_busy_timeout(database, 2000)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try execute("""
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=FULL;
        PRAGMA secure_delete=ON;
        CREATE TABLE IF NOT EXISTS changes(
          id TEXT NOT NULL, revision INTEGER NOT NULL, payload BLOB NOT NULL,
          PRIMARY KEY(id,revision)
        ) WITHOUT ROWID;
        """)
    }

    deinit { sqlite3_close(database) }

    func keys() throws -> [UUID] {
        var result: [UUID] = []
        try statement("SELECT DISTINCT id FROM changes") { query in
            try rows(query) {
                guard let string = sqlite3_column_text(query, 0), let id = UUID(uuidString: String(cString: string))
                else { throw CocoaError(.fileReadCorruptFile) }
                result.append(id)
            }
        }
        return result
    }

    func read(id: UUID, visit: (Int, Data) throws -> Void) throws {
        try statement("SELECT revision,payload FROM changes WHERE id=? ORDER BY revision", id) { query in
            try rows(query) {
                guard let blob = sqlite3_column_blob(query, 1) else { throw CocoaError(.fileReadCorruptFile) }
                let size = Int(sqlite3_column_bytes(query, 1))
                try visit(Int(sqlite3_column_int64(query, 0)), Data(bytes: blob, count: size))
            }
        }
    }

    func write(_ data: Data, id: UUID, revision: Int, checkpoint: Bool) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            var previous: Int?
            try statement("SELECT revision FROM changes WHERE id=? ORDER BY revision DESC LIMIT 1", id) { query in
                try rows(query) { previous = Int(sqlite3_column_int64(query, 0)) }
            }
            guard checkpoint ? (previous ?? -1) < revision : previous == revision - 1 else {
                throw CocoaError(.fileWriteUnknown)
            }
            if checkpoint {
                try statement("DELETE FROM changes WHERE id=?", id) { try finish($0) }
            }
            try statement("INSERT INTO changes VALUES (?,?,?)", id) { query in
                guard sqlite3_bind_int64(query, 2, Int64(revision)) == SQLITE_OK else { throw error }
                try data.withUnsafeBytes { bytes in
                    guard sqlite3_bind_blob64(query, 3, bytes.baseAddress, UInt64(bytes.count), nil) == SQLITE_OK
                    else { throw error }
                    defer { sqlite3_clear_bindings(query) }
                    try finish(query)
                }
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func remove(id: UUID, through revision: Int) throws -> Bool {
        // A newer delta may still depend on the old base. Delete all or none.
        try statement("""
        DELETE FROM changes WHERE id=?1 AND NOT EXISTS
        (SELECT 1 FROM changes WHERE id=?1 AND revision>?2)
        """, id) { query in
            guard sqlite3_bind_int64(query, 2, Int64(revision)) == SQLITE_OK else { throw error }
            try finish(query)
        }
        return sqlite3_changes(database) > 0
    }

    private var error: CocoaError {
        CocoaError(sqlite3_errcode(database) == SQLITE_FULL ? .fileWriteOutOfSpace : .fileWriteUnknown)
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw error }
    }

    private func statement(_ sql: String, _ id: UUID? = nil, run: (OpaquePointer) throws -> Void) throws {
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &query, nil) == SQLITE_OK, let query else { throw error }
        defer { sqlite3_finalize(query) }
        guard let id else { return try run(query) }
        try id.uuidString.withCString { value in
            guard sqlite3_bind_text(query, 1, value, -1, nil) == SQLITE_OK else { throw error }
            defer { sqlite3_clear_bindings(query) }
            try run(query)
        }
    }

    private func finish(_ query: OpaquePointer) throws {
        guard sqlite3_step(query) == SQLITE_DONE else { throw error }
    }

    private func rows(_ query: OpaquePointer, read: () throws -> Void) throws {
        while true {
            switch sqlite3_step(query) {
            case SQLITE_DONE: return
            case SQLITE_ROW: try read()
            default: throw error
            }
        }
    }
}
