import Foundation
@preconcurrency import WebKit

/// Serves one isolated SVG presentation. A constant HTML viewport owns WebKit's
/// page scale while its single embedded document receives the exact prepared SVG
/// bytes. Authored relative resources may only resolve inside the sibling
/// directory captured by that same prepared source.
final class SVGResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "oneview-svg"

    let presentationURL: URL
    let sourceURL: URL

    private let sourceData: Data
    private let presentationData: Data
    private let presentationPath: String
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
        presentationData = Self.makePresentationDocument(
            sourceSize: source.sourceGeometry.size
        )
        resourceRoot = try? EmbeddedDocumentResourceRoot(source.resourceRoot)
        presentationURL = Self.makeURL(
            presentationID: presentationID,
            path: "/presentation.html"
        )
        sourceURL = Self.makeURL(
            presentationID: presentationID,
            path: "/source.svg"
        )
        presentationPath = presentationURL.path
        sourcePath = sourceURL.path
        streamer = URLSchemeResourceStreamer(chunkSize: chunkSize)
        self.queue = queue
    }

    func isPresentationURL(_ url: URL) -> Bool {
        url.scheme == Self.scheme
            && url.host == presentationURL.host
            && url.path == presentationPath
    }

    func isSourceDocumentURL(_ url: URL) -> Bool {
        url.scheme == Self.scheme
            && url.host == sourceURL.host
            && url.path == sourcePath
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
        activeLoads.cancel(taskID: ObjectIdentifier(task as AnyObject))
    }

    func cancelAll() {
        activeLoads.cancelAll()
    }

    private nonisolated func enqueue(_ load: URLSchemeLoad, taskID: ObjectIdentifier?) {
        queue.async { [weak self] in
            guard let self else { return }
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
    }

    private nonisolated func resource(for requestURL: URL) throws -> URLSchemeResource {
        guard requestURL.scheme == Self.scheme,
              requestURL.host == presentationURL.host
        else { throw URLError(.badURL) }

        let path = requestURL.path
        if path == presentationPath {
            return URLSchemeResource(
                data: presentationData,
                mimeType: "text/html"
            )
        }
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

    private nonisolated static func makePresentationDocument(sourceSize: CGSize) -> Data {
        Data(
            """
            <!doctype html>
            <html>
            <head>
              <meta charset="utf-8">
              <meta name="color-scheme" content="light dark">
              <style>
                html, body {
                  display: block;
                  width: 100%;
                  height: 100%;
                  margin: 0;
                  padding: 0;
                  border: 0;
                  overflow: hidden;
                  background: transparent;
                }
                #oneview-svg-document {
                  display: block;
                  width: \(Double(sourceSize.width))px;
                  height: \(Double(sourceSize.height))px;
                  margin: 0;
                  padding: 0;
                  border: 0;
                  overflow: hidden;
                  background: transparent;
                }
                ::-webkit-scrollbar { width: 0; height: 0; display: none; }
              </style>
            </head>
            <body><object id="oneview-svg-document" type="image/svg+xml" data="source.svg"></object></body>
            </html>
            """.utf8
        )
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
