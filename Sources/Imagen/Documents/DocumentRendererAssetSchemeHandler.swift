import Foundation
@preconcurrency import WebKit

final class DocumentRendererAssetSchemeHandler: NSObject, WKURLSchemeHandler, @unchecked Sendable {
    typealias DataLoader = @Sendable (URL) throws -> Data

    nonisolated static let scheme = "imagen-renderer"

    private nonisolated static let assets: [String: Asset] = [
        "beautiful-mermaid-worker.min.js": Asset(
            resourceName: "beautiful-mermaid-worker.min",
            resourceExtension: "js",
            subdirectory: "Resources/DocumentRenderer",
            runtimePath: "DocumentRenderer/beautiful-mermaid-worker.min.js",
            mimeType: "application/javascript"
        ),
        "markdown-live-editor.min.js": Asset(
            resourceName: "markdown-live-editor.min",
            resourceExtension: "js",
            subdirectory: "Resources/DocumentRenderer",
            runtimePath: "DocumentRenderer/markdown-live-editor.min.js",
            mimeType: "application/javascript"
        ),
        "mermaid.min.js": Asset(
            resourceName: "mermaid.min",
            resourceExtension: "js",
            subdirectory: "Resources/DocumentRenderer",
            runtimePath: "DocumentRenderer/mermaid.min.js",
            mimeType: "application/javascript"
        ),
    ]

    private let lock = NSLock()
    private let queue: DispatchQueue
    private let dataLoader: DataLoader
    private nonisolated(unsafe) var activeLoads: [ObjectIdentifier: URLSchemeLoad] = [:]

    init(
        queue: DispatchQueue = DispatchQueue(
            label: "imagen.document-renderer-asset-loader",
            qos: .userInitiated,
            attributes: .concurrent
        ),
        dataLoader: @escaping DataLoader = {
            try Data(contentsOf: $0, options: .mappedIfSafe)
        }
    ) {
        self.queue = queue
        self.dataLoader = dataLoader
    }

    func webView(_: WKWebView, start task: WKURLSchemeTask) {
        let taskID = ObjectIdentifier(task as AnyObject)
        let load = URLSchemeLoad(
            request: task.request,
            consumer: WebKitURLSchemeLoadConsumer(task: task)
        )
        lock.withLock { activeLoads[taskID] = load }
        enqueue(load, taskID: taskID)
    }

    @discardableResult
    func startLoad(request: URLRequest, consumer: any URLSchemeLoadConsumer) -> URLSchemeLoad {
        let load = URLSchemeLoad(request: request, consumer: consumer)
        enqueue(load, taskID: nil)
        return load
    }

    func webView(_: WKWebView, stop task: WKURLSchemeTask) {
        let taskID = ObjectIdentifier(task as AnyObject)
        lock.withLock { activeLoads.removeValue(forKey: taskID) }?.cancel()
    }

    private nonisolated func enqueue(_ load: URLSchemeLoad, taskID: ObjectIdentifier?) {
        queue.async { [weak self] in
            self?.serve(load, taskID: taskID)
        }
    }

    private nonisolated func serve(_ load: URLSchemeLoad, taskID: ObjectIdentifier?) {
        do {
            let (requestURL, asset) = try Self.asset(for: load.request)
            guard !load.isCancelled else { return }
            let data = try dataLoader(asset.url)
            guard !load.isCancelled else { return }
            let response = URLResponse(
                url: requestURL,
                mimeType: asset.mimeType,
                expectedContentLength: data.count,
                textEncodingName: "utf-8"
            )
            guard load.receive(response), load.receive(data) else { return }
            finish(load, taskID: taskID)
        } catch {
            fail(load, taskID: taskID, error: error)
        }
    }

    private nonisolated func finish(_ load: URLSchemeLoad, taskID: ObjectIdentifier?) {
        guard taskID.map({ isActiveLoad($0, load: load) }) ?? true else { return }
        load.finish()
        removeActiveLoad(taskID, matching: load)
    }

    private nonisolated func fail(_ load: URLSchemeLoad, taskID: ObjectIdentifier?, error: Error) {
        guard taskID.map({ isActiveLoad($0, load: load) }) ?? true else { return }
        load.fail(with: error)
        removeActiveLoad(taskID, matching: load)
    }

    private nonisolated func isActiveLoad(_ taskID: ObjectIdentifier, load: URLSchemeLoad) -> Bool {
        lock.withLock { activeLoads[taskID] === load }
    }

    private nonisolated func removeActiveLoad(_ taskID: ObjectIdentifier?, matching load: URLSchemeLoad) {
        guard let taskID else { return }
        lock.withLock {
            guard activeLoads[taskID] === load else { return }
            activeLoads.removeValue(forKey: taskID)
        }
    }

    private nonisolated static func asset(for request: URLRequest) throws -> (URL, Asset) {
        guard let requestURL = request.url,
              requestURL.scheme == scheme,
              requestURL.host == "assets",
              requestURL.path == "/\(requestURL.lastPathComponent)",
              let asset = assets[requestURL.lastPathComponent]
        else { throw URLError(.fileDoesNotExist) }
        return (requestURL, asset)
    }

    private struct Asset {
        let resourceName: String
        let resourceExtension: String
        let subdirectory: String
        let runtimePath: String
        let mimeType: String

        var url: URL {
            get throws {
                let bundledURL = Bundle.main.resourceURL?
                    .appendingPathComponent(runtimePath)
                let packageURL = Bundle.module.url(
                    forResource: resourceName,
                    withExtension: resourceExtension,
                    subdirectory: subdirectory
                )
                guard let url = bundledURL.flatMap({ FileManager.default.fileExists(atPath: $0.path) ? $0 : nil })
                    ?? packageURL
                else {
                    throw URLError(.fileDoesNotExist)
                }
                return url
            }
        }
    }
}
