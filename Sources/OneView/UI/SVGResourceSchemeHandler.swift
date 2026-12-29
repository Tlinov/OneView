import Foundation
@preconcurrency import WebKit

/// Serves one isolated SVG document from the exact admitted bytes. The SVG is
/// WebKit's main document, so responsive layout, paint, and authored behavior
/// have one frame owner. Relative resources may only resolve inside the sibling
/// directory captured by that same prepared source.
final class SVGResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "oneview-svg"

    let sourceURL: URL
    @MainActor var drawingPixels: SVGDrawingPixels?

    private let sourceData: Data
    private let sourcePath: String
    private let activeLoads = URLSchemeLoadRegistry()
    private let queue: DispatchQueue
    private let streamer: URLSchemeResourceStreamer
    private let resourceRoot: EmbeddedDocumentResourceRoot?

    init(
        source: SVGPreparedSource,
        presentationID: UUID = UUID(),
        chunkSize: Int = 256 * 1024,
        queue: DispatchQueue = DispatchQueue(
            label: "oneview.svg-resource-loader",
            qos: .userInitiated,
            attributes: .concurrent
        )
    ) {
        sourceData = source.sourceData
        resourceRoot = source.resourceRoot
        sourceURL = Self.makeURL(
            presentationID: presentationID,
            path: "/document.svg"
        )
        sourcePath = sourceURL.path
        streamer = URLSchemeResourceStreamer(chunkSize: chunkSize)
        self.queue = queue
    }

    func isSourceDocumentURL(_ url: URL) -> Bool {
        url.scheme == Self.scheme
            && url.host == sourceURL.host
            && url.user == nil && url.password == nil && url.port == nil
            && url.path == sourcePath
    }

    func webView(_: WKWebView, start task: WKURLSchemeTask) {
        if drawingPixels?.receive(task) == true { return }
        let taskID = ObjectIdentifier(task as AnyObject)
        let load = URLSchemeLoad(
            request: task.request,
            consumer: WebKitURLSchemeLoadConsumer(task: task)
        )
        activeLoads.register(load, for: taskID)
        schedule(load, taskID: taskID)
    }

    @discardableResult
    func startLoad(request: URLRequest, consumer: URLSchemeLoadConsumer) -> URLSchemeLoad {
        let load = URLSchemeLoad(request: request, consumer: consumer)
        schedule(load, taskID: nil)
        return load
    }

    func webView(_: WKWebView, stop task: WKURLSchemeTask) {
        activeLoads.cancel(taskID: ObjectIdentifier(task as AnyObject))
    }

    func cancelAll() {
        activeLoads.cancelAll()
    }

    private func schedule(_ load: URLSchemeLoad, taskID: ObjectIdentifier?) {
        // A single resident source chunk needs no file I/O. WebKit callbacks
        // still run in order on the main queue and can be cancelled until delivery.
        if let url = load.request.url, isSourceDocumentURL(url), sourceData.count <= streamer.chunkSize {
            deliver(load, taskID: taskID)
            return
        }
        queue.async { [weak self] in
            self?.deliver(load, taskID: taskID)
        }
    }

    private nonisolated func deliver(_ load: URLSchemeLoad, taskID: ObjectIdentifier?) {
        do {
            guard let responseURL = load.request.url else { throw URLError(.badURL) }
            let resource = try resource(for: responseURL)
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

    private nonisolated func resource(for requestURL: URL) throws -> URLSchemeResource {
        guard requestURL.scheme == Self.scheme,
              requestURL.host == sourceURL.host
        else { throw URLError(.badURL) }

        let path = requestURL.path
        if path == sourcePath {
            return URLSchemeResource(data: sourceData, mimeType: "image/svg+xml")
        }

        guard let resourceRoot else { throw URLError(.noPermissionsToReadFile) }
        return try resourceRoot.authorizeAndOpen(resourceURL: requestURL, policy: .svg)
    }

    private nonisolated func finish(taskID: ObjectIdentifier?, load: URLSchemeLoad) {
        guard taskID.map({ activeLoads.contains(load, for: $0) }) ?? true else { return }
        load.finish()
        scheduleRemoval(taskID, load: load)
    }

    private nonisolated func fail(
        taskID: ObjectIdentifier?,
        load: URLSchemeLoad,
        error: Error
    ) {
        guard taskID.map({ activeLoads.contains(load, for: $0) }) ?? true else { return }
        load.fail(with: error)
        scheduleRemoval(taskID, load: load)
    }

    private nonisolated func scheduleRemoval(_ taskID: ObjectIdentifier?, load: URLSchemeLoad) {
        guard taskID != nil else { return }
        DispatchQueue.main.async { [weak self] in
            self?.activeLoads.remove(load, for: taskID)
        }
    }

    private nonisolated static func makeURL(
        presentationID: UUID,
        path: String
    ) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "document-\(presentationID.uuidString.lowercased())"
        components.path = path
        return components.url!
    }
}
