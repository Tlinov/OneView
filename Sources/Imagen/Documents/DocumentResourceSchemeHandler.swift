import Foundation
import UniformTypeIdentifiers
@preconcurrency import WebKit

final class DocumentResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "imagen-document"

    private let lock = NSLock()
    private let queue: DispatchQueue
    private let chunkSize: Int
    private nonisolated(unsafe) var roots: [String: URL] = [:]
    private nonisolated(unsafe) var activeLoads: [ObjectIdentifier: ResourceLoad] = [:]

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
        let load = ResourceLoad(
            request: task.request,
            consumer: WebKitResourceConsumer(task: task)
        )
        lock.lock()
        activeLoads[taskID] = load
        lock.unlock()
        enqueue(load, taskID: taskID)
    }

    @discardableResult
    func startLoad(request: URLRequest, consumer: DocumentResourceLoadConsumer) -> ResourceLoad {
        let load = ResourceLoad(request: request, consumer: consumer)
        enqueue(load, taskID: nil)
        return load
    }

    func webView(_: WKWebView, stop task: WKURLSchemeTask) {
        let taskID = ObjectIdentifier(task as AnyObject)
        lock.lock()
        let load = activeLoads.removeValue(forKey: taskID)
        lock.unlock()
        load?.cancel()
    }

    private nonisolated func enqueue(_ load: ResourceLoad, taskID: ObjectIdentifier?) {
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
        load: ResourceLoad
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

    private nonisolated func finish(taskID: ObjectIdentifier?, load: ResourceLoad) {
        guard taskID.map({ isActiveLoad($0, load: load) }) ?? true else { return }
        load.finish()
        if let taskID {
            _ = removeActiveLoad(taskID, matching: load)
        }
    }

    private nonisolated func fail(taskID: ObjectIdentifier?, load: ResourceLoad, error: Error) {
        guard taskID.map({ isActiveLoad($0, load: load) }) ?? true else { return }
        load.fail(with: error)
        if let taskID {
            _ = removeActiveLoad(taskID, matching: load)
        }
    }

    private nonisolated func isActiveLoad(_ taskID: ObjectIdentifier, load: ResourceLoad) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeLoads[taskID] === load
    }

    private nonisolated func removeActiveLoad(
        _ taskID: ObjectIdentifier,
        matching load: ResourceLoad
    ) -> ResourceLoad? {
        lock.lock()
        defer { lock.unlock() }
        guard activeLoads[taskID] === load else { return nil }
        return activeLoads.removeValue(forKey: taskID)
    }

    private nonisolated func response(for url: URL, resource: Resource, range: ResourceRange) -> URLResponse {
        let mimeType = resource.contentType.preferredMIMEType ?? "application/octet-stream"
        guard range.isPartial else {
            return HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Accept-Ranges": "bytes",
                    "Content-Length": String(resource.fileSize),
                    "Content-Type": mimeType,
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
        guard target.isInside(root) else { throw URLError(.noPermissionsToReadFile) }
        let values = try target.resourceValues(forKeys: [
            .contentTypeKey,
            .fileSizeKey,
            .isExecutableKey,
            .isPackageKey,
            .isRegularFileKey,
        ])
        guard values.isRegularFile == true,
              values.isPackage != true,
              values.isExecutable != true,
              let contentType = values.contentType,
              let fileSize = values.fileSize,
              fileSize >= 0,
              Self.allowedContentType(contentType)
        else { throw URLError(.noPermissionsToReadFile) }
        return Resource(url: target, contentType: contentType, fileSize: fileSize)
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

    private struct Resource {
        let url: URL
        let contentType: UTType
        let fileSize: Int
    }
}

protocol DocumentResourceLoadConsumer: AnyObject, Sendable {
    func didReceive(_ response: URLResponse)
    func didReceive(_ data: Data)
    func didFinish()
    func didFailWithError(_ error: Error)
}

private final class WebKitResourceConsumer: DocumentResourceLoadConsumer, @unchecked Sendable {
    weak var task: WKURLSchemeTask?

    init(task: WKURLSchemeTask) {
        self.task = task
    }

    func didReceive(_ response: URLResponse) {
        task?.didReceive(response)
    }

    func didReceive(_ data: Data) {
        task?.didReceive(data)
    }

    func didFinish() {
        task?.didFinish()
    }

    func didFailWithError(_ error: Error) {
        task?.didFailWithError(error)
    }
}

final class ResourceLoad: @unchecked Sendable {
    private enum State {
        case active
        case cancelled
        case completed
    }

    let request: URLRequest
    private let consumer: DocumentResourceLoadConsumer
    private let lock = NSRecursiveLock()
    private var state = State.active

    init(request: URLRequest, consumer: DocumentResourceLoadConsumer) {
        self.request = request
        self.consumer = consumer
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return state != .active
    }

    func cancel() {
        lock.lock()
        if state == .active {
            state = .cancelled
        }
        lock.unlock()
    }

    @discardableResult
    func receive(_ response: URLResponse) -> Bool {
        deliver { $0.didReceive(response) }
    }

    @discardableResult
    func receive(_ data: Data) -> Bool {
        deliver { $0.didReceive(data) }
    }

    @discardableResult
    func finish() -> Bool {
        complete { $0.didFinish() }
    }

    @discardableResult
    func fail(with error: Error) -> Bool {
        complete { $0.didFailWithError(error) }
    }

    private func deliver(_ callback: (DocumentResourceLoadConsumer) -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard state == .active else { return false }
        callback(consumer)
        return true
    }

    private func complete(_ callback: (DocumentResourceLoadConsumer) -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard state == .active else { return false }
        state = .completed
        callback(consumer)
        return true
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

private extension URL {
    func isInside(_ directory: URL) -> Bool {
        path == directory.path || path.hasPrefix(directory.path + "/")
    }
}
