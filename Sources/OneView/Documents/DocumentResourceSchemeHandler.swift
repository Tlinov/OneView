import Foundation
@preconcurrency import WebKit

final class DocumentResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "oneview-document"

    private let lock = NSLock()
    private let activeLoads = URLSchemeLoadRegistry()
    private let queue: DispatchQueue
    private let streamer: URLSchemeResourceStreamer
    private nonisolated(unsafe) var roots: [String: EmbeddedDocumentResourceRoot] = [:]

    init(
        chunkSize: Int = 256 * 1024,
        queue: DispatchQueue = DispatchQueue(
            label: "oneview.document-resource-loader",
            qos: .userInitiated,
            attributes: .concurrent
        )
    ) {
        streamer = URLSchemeResourceStreamer(chunkSize: chunkSize)
        self.queue = queue
    }

    func register(documentID: String, root: URL) -> URL {
        let openedRoot = try? EmbeddedDocumentResourceRoot(root)
        lock.lock()
        roots[documentID] = openedRoot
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
                guard let responseURL = load.request.url else { throw URLError(.badURL) }
                try streamer.stream(
                    resource,
                    request: load.request,
                    responseURL: responseURL,
                    into: load
                )
                finish(taskID: taskID, load: load)
            } catch {
                fail(taskID: taskID, load: load, error: error)
            }
        }
    }

    private nonisolated func finish(taskID: ObjectIdentifier?, load: URLSchemeLoad) {
        guard taskID.map({ isActiveLoad($0, load: load) }) ?? true else { return }
        load.finish()
        scheduleActiveLoadRemoval(taskID, matching: load)
    }

    private nonisolated func fail(taskID: ObjectIdentifier?, load: URLSchemeLoad, error: Error) {
        guard taskID.map({ isActiveLoad($0, load: load) }) ?? true else { return }
        load.fail(with: error)
        scheduleActiveLoadRemoval(taskID, matching: load)
    }

    private nonisolated func isActiveLoad(_ taskID: ObjectIdentifier, load: URLSchemeLoad) -> Bool {
        activeLoads.contains(load, for: taskID)
    }

    private nonisolated func scheduleActiveLoadRemoval(
        _ taskID: ObjectIdentifier?,
        matching load: URLSchemeLoad
    ) {
        guard taskID != nil else { return }
        DispatchQueue.main.async { [weak self] in
            self?.activeLoads.remove(load, for: taskID)
        }
    }

    private nonisolated func resource(for request: URLRequest) throws -> URLSchemeResource {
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
        return try root.authorizeAndOpen(fileURL: requestedURL, policy: .textDocument)
    }

    private nonisolated func registeredRoot(
        for documentID: String
    ) -> EmbeddedDocumentResourceRoot? {
        lock.lock()
        defer { lock.unlock() }
        return roots[documentID]
    }
}
