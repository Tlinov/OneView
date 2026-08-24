import Foundation
@preconcurrency import WebKit

/// Routes the shared SVG WebKit process seed to one exact prepared document.
/// Each presentation owns a unique host, while every mutable route is guarded
/// by this registry's lock.
final class SVGResourceSchemeRouter: NSObject, WKURLSchemeHandler, @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [String: SVGResourceSchemeHandler] = [:]

    func register(_ handler: SVGResourceSchemeHandler) {
        guard let host = handler.presentationURL.host else { return }
        lock.withLock { handlers[host] = handler }
    }

    func retire(_ handler: SVGResourceSchemeHandler) {
        guard let host = handler.presentationURL.host else { return }
        let removed = lock.withLock {
            guard handlers[host] === handler else { return false }
            handlers.removeValue(forKey: host)
            return true
        }
        if removed {
            handler.cancelAll()
        }
    }

    func containsRoute(for handler: SVGResourceSchemeHandler) -> Bool {
        guard let host = handler.presentationURL.host else { return false }
        return lock.withLock { handlers[host] === handler }
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let handler = handler(for: task.request) else {
            reject(task.request, consumer: WebKitURLSchemeLoadConsumer(task: task))
            return
        }
        handler.webView(webView, start: task)
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        handler(for: task.request)?.webView(webView, stop: task)
    }

    @discardableResult
    func startLoad(
        request: URLRequest,
        consumer: URLSchemeLoadConsumer
    ) -> URLSchemeLoad {
        guard let handler = handler(for: request) else {
            return reject(request, consumer: consumer)
        }
        return handler.startLoad(request: request, consumer: consumer)
    }

    private func handler(for request: URLRequest) -> SVGResourceSchemeHandler? {
        guard request.url?.scheme == SVGResourceSchemeHandler.scheme,
              let host = request.url?.host
        else { return nil }
        return lock.withLock { handlers[host] }
    }

    @discardableResult
    private func reject(
        _ request: URLRequest,
        consumer: URLSchemeLoadConsumer
    ) -> URLSchemeLoad {
        let load = URLSchemeLoad(request: request, consumer: consumer)
        load.fail(with: URLError(.badURL))
        return load
    }
}
