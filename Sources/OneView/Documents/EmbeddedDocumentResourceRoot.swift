import Darwin
import Foundation
import Synchronization

/// Captures directory identity during source preparation. Opening a selected
/// document never requires read access to its whole folder. Only a request for
/// a linked file acquires the traversal descriptor, on the resource worker.
final class EmbeddedDocumentResourceRoot: Sendable, Equatable {
    private enum Handle {
        case reference(CFURL)
        case opened(Int32)
    }

    private let canonicalRoot: URL
    private let identity: DirectoryIdentity
    private let authorizedRootPrefixes: [[String]]
    private let handle: Mutex<Handle>

    init(_ rootURL: URL) throws {
        let requestedRoot = rootURL.standardizedFileURL
        let requestedComponents = try EmbeddedDocumentResourcePath.fileComponents(of: requestedRoot)
        let canonicalComponents = try Self.canonicalComponents(of: requestedRoot)
        canonicalRoot = URL(fileURLWithPath: "/" + canonicalComponents.joined(separator: "/"), isDirectory: true)
        var metadata = stat()
        guard canonicalRoot.withUnsafeFileSystemRepresentation({ Darwin.lstat($0, &metadata) }) == 0,
              metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
        else { throw URLError(.noPermissionsToReadFile) }
        identity = DirectoryIdentity(metadata)
        authorizedRootPrefixes = [requestedComponents, canonicalComponents]
            .sorted(by: { $0.count > $1.count })

        // A file reference follows a moved directory. Volumes without that
        // facility need a descriptor from registration to preserve its identity.
        let reference = CFURLCreateFileReferenceURL(nil, canonicalRoot as CFURL, nil)?.takeRetainedValue()
        if let reference, CFURLIsFileReferenceURL(reference) {
            handle = Mutex(.reference(reference))
        } else {
            handle = try Mutex(.opened(Self.openDirectory(at: canonicalRoot, matching: identity)))
        }
    }

    deinit {
        handle.withLock {
            if case let .opened(descriptor) = $0 { Darwin.close(descriptor) }
        }
    }

    static func == (lhs: EmbeddedDocumentResourceRoot, rhs: EmbeddedDocumentResourceRoot) -> Bool {
        lhs.canonicalRoot == rhs.canonicalRoot && lhs.identity == rhs.identity
    }

    private func directoryDescriptor() throws -> Int32 {
        try handle.withLock { handle in
            switch handle {
            case let .opened(descriptor):
                return descriptor
            case let .reference(reference):
                guard let url = CFURLCreateFilePathURL(nil, reference, nil)?.takeRetainedValue() else {
                    throw URLError(.noPermissionsToReadFile)
                }
                let descriptor = try Self.openDirectory(at: url as URL, matching: identity)
                handle = .opened(descriptor)
                return descriptor
            }
        }
    }

    private static func openDirectory(at url: URL, matching identity: DirectoryIdentity) throws -> Int32 {
        let opened = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.open(path, O_SEARCH | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        }
        guard opened >= 0 else { throw URLError(.noPermissionsToReadFile) }
        var metadata = stat()
        guard Darwin.fstat(opened, &metadata) == 0,
              metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              DirectoryIdentity(metadata) == identity
        else {
            Darwin.close(opened)
            throw URLError(.noPermissionsToReadFile)
        }
        return opened
    }

    func authorizeAndOpen(
        fileURL targetURL: URL,
        policy: EmbeddedDocumentResourcePolicy
    ) throws -> URLSchemeResource {
        try openResource(components: relativeComponents(for: targetURL), policy: policy)
    }

    func authorizeAndOpen(
        resourceURL: URL,
        policy: EmbeddedDocumentResourcePolicy
    ) throws -> URLSchemeResource {
        try openResource(
            components: EmbeddedDocumentResourcePath.resourceComponents(of: resourceURL),
            policy: policy
        )
    }

    private func relativeComponents(for targetURL: URL) throws -> [String] {
        let targetComponents = try EmbeddedDocumentResourcePath.fileComponents(of: targetURL)
        guard let prefix = authorizedRootPrefixes.first(where: {
            targetComponents.count > $0.count
                && targetComponents.prefix($0.count).elementsEqual($0)
        })
        else { throw URLError(.noPermissionsToReadFile) }
        return Array(targetComponents.dropFirst(prefix.count))
    }

    private func openResource(
        components: [String],
        policy: EmbeddedDocumentResourcePolicy
    ) throws -> URLSchemeResource {
        guard let fileName = components.last, !components.isEmpty else {
            throw URLError(.noPermissionsToReadFile)
        }
        let mimeType = try policy.mimeType(forFileName: fileName)
        var directoryDescriptor = try directoryDescriptor()
        var ownsDirectoryDescriptor = false
        defer {
            if ownsDirectoryDescriptor { Darwin.close(directoryDescriptor) }
        }

        for component in components.dropLast() {
            guard policy.admitsDirectoryComponent(component) else {
                throw URLError(.noPermissionsToReadFile)
            }
            let nextDescriptor = try Self.openat(
                directoryDescriptor: directoryDescriptor,
                component: component,
                flags: O_SEARCH | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
            )
            do {
                try Self.requireDirectory(nextDescriptor)
            } catch {
                Darwin.close(nextDescriptor)
                throw error
            }
            if ownsDirectoryDescriptor { Darwin.close(directoryDescriptor) }
            directoryDescriptor = nextDescriptor
            ownsDirectoryDescriptor = true
        }

        let fileDescriptor = try Self.openat(
            directoryDescriptor: directoryDescriptor,
            component: fileName,
            flags: O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        )
        do {
            let size = try Self.requireRegularNonExecutableFile(fileDescriptor)
            return URLSchemeResource(
                fileHandle: FileHandle(fileDescriptor: fileDescriptor, closeOnDealloc: true),
                mimeType: mimeType,
                size: size
            )
        } catch {
            Darwin.close(fileDescriptor)
            throw error
        }
    }

    private static func canonicalComponents(of rootURL: URL) throws -> [String] {
        let resolvedPath: String? = rootURL.withUnsafeFileSystemRepresentation { path in
            guard let path, let resolved = Darwin.realpath(path, nil) else { return nil }
            defer { Darwin.free(resolved) }
            return String(validatingCString: resolved)
        }
        guard let resolvedPath, resolvedPath.hasPrefix("/") else {
            throw URLError(.noPermissionsToReadFile)
        }
        return resolvedPath.split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
    }

    private static func openat(
        directoryDescriptor: Int32,
        component: String,
        flags: Int32
    ) throws -> Int32 {
        let result = component.withCString {
            Darwin.openat(directoryDescriptor, $0, flags)
        }
        guard result >= 0 else { throw URLError(.noPermissionsToReadFile) }
        return result
    }

    private static func requireDirectory(_ descriptor: Int32) throws {
        var metadata = stat()
        guard Darwin.fstat(descriptor, &metadata) == 0,
              metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
        else { throw URLError(.noPermissionsToReadFile) }
    }

    private static func requireRegularNonExecutableFile(_ descriptor: Int32) throws -> Int {
        var metadata = stat()
        let executableBits = mode_t(S_IXUSR | S_IXGRP | S_IXOTH)
        guard Darwin.fstat(descriptor, &metadata) == 0,
              metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              metadata.st_mode & executableBits == 0,
              metadata.st_size >= 0,
              UInt64(metadata.st_size) <= UInt64(Int.max)
        else { throw URLError(.noPermissionsToReadFile) }
        return Int(metadata.st_size)
    }
}

private struct DirectoryIdentity: Equatable {
    let device: dev_t
    let inode: ino_t
    let generation: UInt32

    init(_ metadata: stat) {
        device = metadata.st_dev
        inode = metadata.st_ino
        generation = metadata.st_gen
    }
}

private enum EmbeddedDocumentResourcePath {
    static func resourceComponents(of url: URL) throws -> [String] {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        return try decodedComponents(
            of: components.percentEncodedPath,
            requiresAbsolutePath: true,
            allowsTrailingSlash: false
        )
    }

    static func fileComponents(of url: URL) throws -> [String] {
        guard url.isFileURL,
              url.host == nil || url.host?.isEmpty == true || url.host == "localhost",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { throw URLError(.badURL) }
        return try decodedComponents(
            of: components.percentEncodedPath,
            requiresAbsolutePath: true,
            allowsTrailingSlash: true
        )
    }

    private static func decodedComponents(
        of percentEncodedPath: String,
        requiresAbsolutePath: Bool,
        allowsTrailingSlash: Bool
    ) throws -> [String] {
        guard !percentEncodedPath.isEmpty,
              !requiresAbsolutePath || percentEncodedPath.hasPrefix("/")
        else { throw URLError(.badURL) }

        var encodedComponents = percentEncodedPath.split(
            separator: "/",
            omittingEmptySubsequences: false
        )
        if requiresAbsolutePath { encodedComponents.removeFirst() }
        if allowsTrailingSlash, encodedComponents.last?.isEmpty == true {
            encodedComponents.removeLast()
        }
        guard encodedComponents.allSatisfy({ !$0.isEmpty }) || encodedComponents.isEmpty else {
            throw URLError(.noPermissionsToReadFile)
        }

        return try encodedComponents.map { encoded in
            guard let decoded = String(encoded).removingPercentEncoding,
                  isSafe(component: decoded)
            else { throw URLError(.noPermissionsToReadFile) }
            return decoded
        }
    }

    private static func isSafe(component: String) -> Bool {
        guard !component.isEmpty,
              !component.contains("/"),
              !component.contains("\0")
        else { return false }

        var candidate = component
        var seen: Set<String> = []
        while seen.insert(candidate).inserted {
            let isTraversal = candidate.isEmpty
                || candidate == "."
                || candidate == ".."
                || candidate.contains("/")
                || candidate.contains("\0")
            if isTraversal { return false }
            guard candidate.contains("%"),
                  let decoded = candidate.removingPercentEncoding,
                  decoded != candidate
            else { break }
            candidate = decoded
        }
        return !candidate.isEmpty
            && candidate != "."
            && candidate != ".."
            && !candidate.contains("/")
            && !candidate.contains("\0")
    }
}
