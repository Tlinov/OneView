import Foundation
import UniformTypeIdentifiers
@preconcurrency import WebKit

/// Serves one SVG presentation. The root response always comes from the exact
/// prepared bytes; authored relative resources may only resolve inside the
/// sibling directory captured by that same prepared source.
final class SVGResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "oneview-svg"

    let presentationURL: URL

    private let sourceData: Data
    private let documentPath: String
    private let activeLoads = URLSchemeLoadRegistry()
    private let queue: DispatchQueue
    private let streamer: URLSchemeResourceStreamer
    private let resourceRoot: URL

    init(
        source: SVGPreparedSource,
        chunkSize: Int = 256 * 1024,
        queue: DispatchQueue = DispatchQueue(
            label: "oneview.svg-resource-loader",
            qos: .userInitiated,
            attributes: .concurrent
        )
    ) {
        sourceData = source.sourceData
        resourceRoot = source.resourceRoot
        presentationURL = Self.makePresentationURL(filename: source.sourceURL.lastPathComponent)
        documentPath = presentationURL.path
        streamer = URLSchemeResourceStreamer(chunkSize: chunkSize)
        self.queue = queue
    }

    func isPresentationURL(_ url: URL) -> Bool {
        url.scheme == Self.scheme
            && url.host == presentationURL.host
            && url.path == documentPath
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
        if path == documentPath {
            return URLSchemeResource(data: sourceData, mimeType: "image/svg+xml")
        }

        let components = path.split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
        else { throw URLError(.noPermissionsToReadFile) }

        let root = resourceRoot
        let target = components.reduce(root) { partial, component in
            partial.appendingPathComponent(component, isDirectory: false)
        }
        .standardizedFileURL
        .resolvingSymlinksInPath()
        guard target.isSameOrDescendant(of: root) else {
            throw URLError(.noPermissionsToReadFile)
        }
        try Self.rejectPackageAncestors(from: root, through: target.deletingLastPathComponent())

        let values = try target.resourceValues(forKeys: [
            .fileSizeKey,
            .isExecutableKey,
            .isPackageKey,
            .isRegularFileKey,
        ])
        guard values.isRegularFile == true,
              values.isPackage != true,
              values.isExecutable != true,
              let size = values.fileSize,
              size >= 0
        else { throw URLError(.noPermissionsToReadFile) }
        let contentType = try? target.resourceValues(forKeys: [.contentTypeKey]).contentType
        let mimeType = try Self.authorizedMIMEType(
            contentType: contentType,
            pathExtension: target.pathExtension
        )
        return URLSchemeResource(fileURL: target, mimeType: mimeType, size: size)
    }

    private nonisolated static func rejectPackageAncestors(
        from root: URL,
        through targetParent: URL
    ) throws {
        var current = targetParent
        while current != root {
            let values = try current.resourceValues(forKeys: [.isPackageKey])
            if values.isPackage == true {
                throw URLError(.noPermissionsToReadFile)
            }
            let parent = current.deletingLastPathComponent()
            guard parent != current, parent.isSameOrDescendant(of: root) else {
                throw URLError(.noPermissionsToReadFile)
            }
            current = parent
        }
    }

    private nonisolated static func authorizedMIMEType(
        contentType: UTType?,
        pathExtension: String
    ) throws -> String {
        let pathExtension = pathExtension.lowercased()
        if let mimeType = imageMIMETypes[pathExtension] {
            let rejectsReportedType = contentType.map {
                !$0.isDynamic && !$0.conforms(to: .image)
            } ?? false
            if rejectsReportedType {
                throw URLError(.noPermissionsToReadFile)
            }
            return mimeType
        }
        if pathExtension == "css" {
            let rejectsReportedType = contentType.map {
                !$0.isDynamic
                    && $0.identifier != "public.css"
                    && $0.preferredMIMEType?.lowercased() != "text/css"
            } ?? false
            if rejectsReportedType {
                throw URLError(.noPermissionsToReadFile)
            }
            return "text/css"
        }
        if let canonical = fontMIMETypes[pathExtension] {
            let allowed = acceptedFontMIMETypes[pathExtension] ?? [canonical]
            let reported = contentType?.preferredMIMEType?.lowercased()
            let rejectsReportedType = contentType.map {
                !$0.isDynamic && reported.map { !allowed.contains($0) } == true
            } ?? false
            if rejectsReportedType {
                throw URLError(.noPermissionsToReadFile)
            }
            return canonical
        }
        throw URLError(.noPermissionsToReadFile)
    }

    private nonisolated static let imageMIMETypes: [String: String] = [
        "avif": "image/avif",
        "bmp": "image/bmp",
        "gif": "image/gif",
        "heic": "image/heic",
        "heif": "image/heif",
        "ico": "image/x-icon",
        "jpeg": "image/jpeg",
        "jpg": "image/jpeg",
        "png": "image/png",
        "svg": "image/svg+xml",
        "tif": "image/tiff",
        "tiff": "image/tiff",
        "webp": "image/webp",
    ]

    private nonisolated static let fontMIMETypes: [String: String] = [
        "otf": "font/otf",
        "ttf": "font/ttf",
        "woff": "font/woff",
        "woff2": "font/woff2",
    ]

    private nonisolated static let acceptedFontMIMETypes: [String: Set<String>] = [
        "otf": ["font/otf", "application/vnd.ms-opentype"],
        "ttf": ["font/ttf", "application/x-font-ttf"],
        "woff": ["font/woff", "application/font-woff"],
        "woff2": ["font/woff2"],
    ]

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

    private nonisolated static func makePresentationURL(filename: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "document"
        components.path = "/\(filename.isEmpty ? "source.svg" : filename)"
        return components.url!
    }
}
