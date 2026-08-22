import Foundation
@preconcurrency import WebKit

final class DocumentRendererAssetSchemeHandler: NSObject, WKURLSchemeHandler, @unchecked Sendable {
    typealias DataLoader = @Sendable (URL) throws -> Data

    nonisolated static let scheme = "oneview-renderer"

    private nonisolated static let exactAssetNames: Set<String> = [
        "beautiful-mermaid-worker.min.js",
        "mermaid-diagram-renderer.min.js",
        "mermaid.min.js",
        "text-document-runtime.min.js",
    ]

    private let activeLoads = URLSchemeLoadRegistry()
    private let queue: DispatchQueue
    private let dataLoader: DataLoader

    init(
        queue: DispatchQueue = DispatchQueue(
            label: "oneview.document-renderer-asset-loader",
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
        activeLoads.register(load, for: taskID)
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
        activeLoads.cancel(taskID: taskID)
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
        activeLoads.contains(load, for: taskID)
    }

    private nonisolated func removeActiveLoad(_ taskID: ObjectIdentifier?, matching load: URLSchemeLoad) {
        guard taskID != nil else { return }
        DispatchQueue.main.async { [weak self] in
            self?.activeLoads.remove(load, for: taskID)
        }
    }

    private nonisolated static func asset(for request: URLRequest) throws -> (URL, Asset) {
        guard let requestURL = request.url,
              requestURL.scheme == scheme,
              requestURL.host == "assets",
              requestURL.path == "/\(requestURL.lastPathComponent)",
              isAllowedAssetName(requestURL.lastPathComponent)
        else { throw URLError(.fileDoesNotExist) }
        return (
            requestURL,
            Asset(fileName: requestURL.lastPathComponent, mimeType: "application/javascript")
        )
    }

    private nonisolated static func isAllowedAssetName(_ name: String) -> Bool {
        exactAssetNames.contains(name)
            || (name.hasPrefix("text-document-") && name.hasSuffix(".js"))
    }

    private struct Asset {
        let fileName: String
        let mimeType: String

        var url: URL {
            get throws {
                try DocumentRendererResource.url(named: fileName)
            }
        }
    }
}
