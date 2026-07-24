import Foundation
import UniformTypeIdentifiers
@preconcurrency import WebKit

final class DocumentResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "imagen-document"

    private let lock = NSLock()
    private let activeLoads = URLSchemeLoadRegistry()
    private let queue: DispatchQueue
    private let chunkSize: Int
    private nonisolated(unsafe) var roots: [String: URL] = [:]

    init(
        chunkSize: Int = 256 * 1024,
        queue: DispatchQueue = DispatchQueue(
            label: "imagen.document-resource-loader",
            qos: .userInitiated,
            attributes: .concurrent
        )
    ) {
        self.chunkSize = max(1, chunkSize)
        self.queue = queue
    }

    func register(documentID: String, root: URL) -> URL {
        lock.lock()
        roots[documentID] = root.standardizedFileURL.resolvingSymlinksInPath()
        lock.unlock()
        return URL(string: "\(Self.scheme)://resource/\(documentID)/")!
    }

    func retain(documentIDs: Set<String>) {
        lock.lock()
        roots = roots.filter { documentIDs.contains($0.key) }
        lock.unlock()
    }

    func webView(_: WKWebView, start task: WKURLSchemeTask) {
        let taskID = ObjectIdentifier(task as AnyObject)
        let load = URLSchemeLoad(
            request: task.request,
            consumer: WebKitURLSchemeLoadConsumer(task: task)
        )
        activeLoads.register(load, for: taskID)
        enqueue(load, taskID: taskID)
    }

    @discardableResult
    func startLoad(request: URLRequest, consumer: URLSchemeLoadConsumer) -> URLSchemeLoad {
        let load = URLSchemeLoad(request: request, consumer: consumer)
        enqueue(load, taskID: nil)
        return load
    }

    func webView(_: WKWebView, stop task: WKURLSchemeTask) {
        let taskID = ObjectIdentifier(task as AnyObject)
        activeLoads.cancel(taskID: taskID)
    }

    private nonisolated func enqueue(_ load: URLSchemeLoad, taskID: ObjectIdentifier?) {
        queue.async { [weak self] in
            guard let self else { return }
            do {
                let resource = try resource(for: load.request)
                let range = try ResourceRange(request: load.request, fileSize: resource.fileSize)
                try stream(resource, range: range, load: load)
                finish(taskID: taskID, load: load)
            } catch {
                fail(taskID: taskID, load: load, error: error)
            }
        }
    }

    private nonisolated func stream(
        _ resource: Resource,
        range: ResourceRange,
        load: URLSchemeLoad
    ) throws {
        guard !load.isCancelled else { return }
        guard load.receive(
            response(for: load.request.url ?? resource.url, resource: resource, range: range)
        ) else { return }

        let handle = try FileHandle(forReadingFrom: resource.url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(range.offset))
        var remaining = range.length
        while remaining > 0 {
            if load.isCancelled { return }
            let count = min(chunkSize, remaining)
            guard let data = try handle.read(upToCount: count), !data.isEmpty else { break }
            if load.isCancelled { return }
            guard load.receive(data) else { return }
            remaining -= data.count
        }
        guard remaining == 0 else { throw URLError(.cannotDecodeRawData) }
    }

    private nonisolated func finish(taskID: ObjectIdentifier?, load: URLSchemeLoad) {
        guard taskID.map({ isActiveLoad($0, load: load) }) ?? true else { return }
        load.finish()
        if let taskID {
            _ = removeActiveLoad(taskID, matching: load)
        }
    }

    private nonisolated func fail(taskID: ObjectIdentifier?, load: URLSchemeLoad, error: Error) {
        guard taskID.map({ isActiveLoad($0, load: load) }) ?? true else { return }
        load.fail(with: error)
        if let taskID {
            _ = removeActiveLoad(taskID, matching: load)
        }
    }

    private nonisolated func isActiveLoad(_ taskID: ObjectIdentifier, load: URLSchemeLoad) -> Bool {
        activeLoads.contains(load, for: taskID)
    }

    private nonisolated func removeActiveLoad(
        _ taskID: ObjectIdentifier,
        matching load: URLSchemeLoad
    ) -> URLSchemeLoad? {
        guard activeLoads.contains(load, for: taskID) else { return nil }
        activeLoads.remove(load, for: taskID)
        return load
    }

    private nonisolated func response(for url: URL, resource: Resource, range: ResourceRange) -> URLResponse {
        let mimeType = resource.mimeType
        guard range.isPartial else {
            return HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Accept-Ranges": "bytes",
                    "Content-Length": String(resource.fileSize),
                    "Content-Type": mimeType,
                    "X-Content-Type-Options": "nosniff",
                ]
            ) ?? URLResponse(
                url: url,
                mimeType: mimeType,
                expectedContentLength: resource.fileSize,
                textEncodingName: nil
            )
        }
        let end = range.offset + range.length - 1
        return HTTPURLResponse(
            url: url,
            statusCode: 206,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Accept-Ranges": "bytes",
                "Content-Length": String(range.length),
                "Content-Range": "bytes \(range.offset)-\(end)/\(resource.fileSize)",
                "Content-Type": mimeType,
                "X-Content-Type-Options": "nosniff",
            ]
        ) ?? URLResponse(
            url: url,
            mimeType: mimeType,
            expectedContentLength: range.length,
            textEncodingName: nil
        )
    }

    private nonisolated func resource(for request: URLRequest) throws -> Resource {
        guard let requestURL = request.url,
              requestURL.scheme == Self.scheme,
              requestURL.host == "resource",
              let documentID = requestURL.pathComponents.dropFirst().first,
              let components = URLComponents(url: requestURL, resolvingAgainstBaseURL: false),
              let encodedURL = components.queryItems?.first(where: { $0.name == "url" })?.value,
              let requestedURL = URL(string: encodedURL),
              requestedURL.isFileURL,
              let root = registeredRoot(for: documentID)
        else { throw URLError(.badURL) }

        let target = requestedURL.standardizedFileURL.resolvingSymlinksInPath()
        guard target.isSameOrDescendant(of: root) else { throw URLError(.noPermissionsToReadFile) }
        let values = try target.resourceValues(forKeys: [
            .fileSizeKey,
            .isExecutableKey,
            .isPackageKey,
            .isRegularFileKey,
        ])
        let contentType = try? target.resourceValues(forKeys: [.contentTypeKey]).contentType
        guard values.isRegularFile == true,
              values.isPackage != true,
              values.isExecutable != true,
              let fileSize = values.fileSize,
              fileSize >= 0,
              let mimeType = Self.allowedMIMEType(for: target, contentType: contentType)
        else { throw URLError(.noPermissionsToReadFile) }
        return Resource(url: target, mimeType: mimeType, fileSize: fileSize)
    }

    private nonisolated func registeredRoot(for documentID: String) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        return roots[documentID]
    }

    private nonisolated static func allowedContentType(_ type: UTType) -> Bool {
        type.conforms(to: .image)
            || type.conforms(to: .movie)
            || type.conforms(to: .audio)
            || type.conforms(to: .pdf)
    }

    private nonisolated static func allowedMIMEType(
        for url: URL,
        contentType: UTType?
    ) -> String? {
        if let contentType, !contentType.isDynamic {
            guard allowedContentType(contentType) else { return nil }
            return contentType.preferredMIMEType
                ?? knownMIMETypes[url.pathExtension.lowercased()]
                ?? "application/octet-stream"
        }

        let ext = url.pathExtension.lowercased()
        let isKnownMedia: Bool = switch MediaFormatPolicy.kind(for: url) {
        case .image, .video:
            true
        case .text, nil:
            audioExtensions.contains(ext)
        }
        guard isKnownMedia else { return nil }

        return knownMIMETypes[ext]
            ?? UTType(filenameExtension: ext)?.preferredMIMEType
            ?? "application/octet-stream"
    }

    private nonisolated static let audioExtensions: Set<String> = [
        "aac", "aif", "aiff", "alac", "au", "flac", "m4a", "mp3",
        "oga", "ogg", "opus", "wav", "wma",
    ]

    private nonisolated static let knownMIMETypes: [String: String] = [
        "aac": "audio/aac",
        "aif": "audio/aiff",
        "aiff": "audio/aiff",
        "avif": "image/avif",
        "bmp": "image/bmp",
        "flac": "audio/flac",
        "gif": "image/gif",
        "heic": "image/heic",
        "heif": "image/heif",
        "ico": "image/x-icon",
        "jpeg": "image/jpeg",
        "jpg": "image/jpeg",
        "m4a": "audio/mp4",
        "m4v": "video/mp4",
        "mov": "video/quicktime",
        "mp3": "audio/mpeg",
        "mp4": "video/mp4",
        "oga": "audio/ogg",
        "ogg": "audio/ogg",
        "ogv": "video/ogg",
        "opus": "audio/ogg",
        "pdf": "application/pdf",
        "png": "image/png",
        "svg": "image/svg+xml",
        "tif": "image/tiff",
        "tiff": "image/tiff",
        "wav": "audio/wav",
        "webm": "video/webm",
        "webp": "image/webp",
    ]

    private struct Resource {
        let url: URL
        let mimeType: String
        let fileSize: Int
    }
}

private struct ResourceRange {
    let offset: Int
    let length: Int
    let isPartial: Bool

    init(request: URLRequest, fileSize: Int) throws {
        guard let header = request.value(forHTTPHeaderField: "Range"), !header.isEmpty else {
            offset = 0
            length = fileSize
            isPartial = false
            return
        }
        guard fileSize > 0,
              header.lowercased().hasPrefix("bytes="),
              let range = Self.parse(header.dropFirst("bytes=".count), fileSize: fileSize)
        else { throw URLError(.badServerResponse) }
        offset = range.offset
        length = range.length
        isPartial = true
    }

    private static func parse(_ value: Substring, fileSize: Int) -> (offset: Int, length: Int)? {
        guard !value.contains(",") else { return nil }
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        if parts[0].isEmpty {
            guard let suffix = Int(parts[1]), suffix > 0 else { return nil }
            let length = min(suffix, fileSize)
            return (max(0, fileSize - length), length)
        }
        guard let start = Int(parts[0]), start >= 0, start < fileSize else { return nil }
        let end = parts[1].isEmpty ? fileSize - 1 : Int(parts[1])
        guard let end, end >= start else { return nil }
        let clampedEnd = min(end, fileSize - 1)
        return (start, clampedEnd - start + 1)
    }
}
