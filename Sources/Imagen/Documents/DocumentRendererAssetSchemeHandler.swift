import Foundation
import WebKit

final class DocumentRendererAssetSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "imagen-renderer"

    private static let assets: [String: Asset] = [
        "mermaid.min.js": Asset(
            resourceName: "mermaid.min",
            resourceExtension: "js",
            subdirectory: "Resources/DocumentRenderer",
            runtimePath: "DocumentRenderer/mermaid.min.js",
            mimeType: "application/javascript"
        ),
    ]

    func webView(_: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let requestURL = urlSchemeTask.request.url,
              requestURL.scheme == Self.scheme,
              requestURL.host == "assets",
              requestURL.path == "/mermaid.min.js",
              let asset = Self.assets[requestURL.lastPathComponent],
              let data = try? Data(contentsOf: asset.url)
        else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        let response = URLResponse(
            url: requestURL,
            mimeType: asset.mimeType,
            expectedContentLength: data.count,
            textEncodingName: "utf-8"
        )
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_: WKWebView, stop _: WKURLSchemeTask) {}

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
