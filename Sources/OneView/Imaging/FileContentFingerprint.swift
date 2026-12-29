import Darwin
import Foundation

/// One metadata identity for the exact filesystem object at a canonical path.
/// Raster, PDF, and semantic source caches all use the same representation.
package enum FileContentFingerprint {
    package struct Identity {
        let fingerprint: String
        let metadata: FileStatIdentity?
    }

    /// The same object and content across a rename; unlike the cache identity,
    /// this deliberately excludes the path and metadata-change timestamp.
    package static func renameStableIdentity(for url: URL) -> String? {
        FileStatIdentity.read(path: url.standardizedFileURL.resolvingSymlinksInPath().path)?.renameStableIdentity
    }

    package static func make(for url: URL) -> String {
        identity(for: url).fingerprint
    }

    /// Keep the full cache key and rename evidence from one descriptor read.
    static func identity(for url: URL) -> Identity {
        let targetURL = url.standardizedFileURL.resolvingSymlinksInPath()
        let identity = FileStatIdentity.read(path: targetURL.path)
        return Identity(
            fingerprint: identity?.fingerprint(path: targetURL.path) ?? "missing|\(targetURL.path)",
            metadata: identity
        )
    }
}

package struct StableFileContentSnapshot {
    package let url: URL
    package let data: Data
    package let fingerprint: String
}

package enum StableFileContentRead {
    case snapshot(StableFileContentSnapshot)
    case changed
}

/// Reads bytes and their identity from the same open file. A replace or write
/// observed during the read is reported to the preparation owner, which can
/// re-admit the new source size before retrying.
package enum StableFileContentReader {
    package static func regularFileSize(_ url: URL) throws -> Int {
        let targetURL = url.standardizedFileURL.resolvingSymlinksInPath()
        guard let identity = FileStatIdentity.read(path: targetURL.path),
              identity.isRegularFile,
              identity.size >= 0
        else {
            throw PresentationPreparationError.unreadable
        }
        return identity.size
    }

    package static func readAttempt(
        _ url: URL,
        expectedBytes: Int,
        maximumBytes: Int
    ) throws -> StableFileContentRead {
        guard expectedBytes >= 0, maximumBytes >= 0, expectedBytes <= maximumBytes else {
            throw PresentationPreparationError.resourceLimitExceeded(
                actualBytes: max(expectedBytes, 0),
                maximumBytes: max(maximumBytes, 0)
            )
        }
        let targetURL = url.standardizedFileURL.resolvingSymlinksInPath()
        // A concurrent replacement by a FIFO must not block the reader
        // before fstat can reject it as a non-regular file.
        let descriptor = Darwin.open(targetURL.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw PresentationPreparationError.unreadable }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }

        guard let before = FileStatIdentity.read(fileDescriptor: handle.fileDescriptor),
              before.isRegularFile,
              before.size >= 0
        else { throw PresentationPreparationError.unreadable }
        guard before.size <= maximumBytes else {
            throw PresentationPreparationError.resourceLimitExceeded(
                actualBytes: before.size,
                maximumBytes: maximumBytes
            )
        }
        guard before.size == expectedBytes else {
            return .changed
        }

        let data: Data
        do {
            data = try readBounded(handle, expectedBytes: expectedBytes)
        } catch {
            if let error = error as? PresentationPreparationError { throw error }
            if error is CancellationError { throw CancellationError() }
            throw PresentationPreparationError.unreadable
        }

        guard let after = FileStatIdentity.read(fileDescriptor: handle.fileDescriptor),
              let currentPath = FileStatIdentity.read(path: targetURL.path),
              before == after,
              after == currentPath,
              after.size == expectedBytes,
              data.count == expectedBytes
        else { return .changed }

        return .snapshot(StableFileContentSnapshot(
            url: targetURL,
            data: data,
            fingerprint: after.fingerprint(path: targetURL.path)
        ))
    }

    private static func readBounded(
        _ handle: FileHandle,
        expectedBytes: Int
    ) throws -> Data {
        let chunkSize = 256 * 1024
        var data = Data()
        data.reserveCapacity(expectedBytes)
        while data.count <= expectedBytes {
            try Task.checkCancellation()
            let remainingThroughOverflowSentinel = expectedBytes - data.count + 1
            let requested = min(chunkSize, remainingThroughOverflowSentinel)
            guard let chunk = try handle.read(upToCount: requested), !chunk.isEmpty else {
                return data
            }
            try Task.checkCancellation()
            data.append(chunk)
            if data.count > expectedBytes {
                return data
            }
        }
        return data
    }
}

struct FileStatIdentity: Equatable {
    let device: UInt64
    let inode: UInt64
    let mode: UInt16
    let size: Int
    let modificationSeconds: Int
    let modificationNanoseconds: Int
    let changeSeconds: Int
    let changeNanoseconds: Int

    var isRegularFile: Bool {
        mode & UInt16(S_IFMT) == UInt16(S_IFREG)
    }

    static func read(path: String) -> Self? {
        let descriptor = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { Darwin.close(descriptor) }
        return read(fileDescriptor: descriptor)
    }

    static func read(fileDescriptor: Int32) -> Self? {
        var value = stat()
        guard fstat(fileDescriptor, &value) == 0 else { return nil }
        return Self(value)
    }

    init(_ value: stat) {
        device = UInt64(value.st_dev)
        inode = UInt64(value.st_ino)
        mode = UInt16(value.st_mode)
        size = Int(value.st_size)
        modificationSeconds = value.st_mtimespec.tv_sec
        modificationNanoseconds = value.st_mtimespec.tv_nsec
        changeSeconds = value.st_ctimespec.tv_sec
        changeNanoseconds = value.st_ctimespec.tv_nsec
    }

    var renameStableIdentity: String {
        [String(device), String(inode), String(size), "\(modificationSeconds).\(modificationNanoseconds)"]
            .joined(separator: "|")
    }

    func fingerprint(path: String) -> String {
        [
            path,
            String(device),
            String(inode),
            String(size),
            "\(modificationSeconds).\(modificationNanoseconds)",
            "\(changeSeconds).\(changeNanoseconds)",
        ].joined(separator: "|")
    }
}
