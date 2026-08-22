import Foundation

enum DocumentRendererResource {
    static func javaScript(named name: String) throws -> String {
        try String(contentsOf: url(named: "\(name).js"), encoding: .utf8)
    }

    static func url(named fileName: String) throws -> URL {
        try url(named: fileName, bundledResourceRoot: Bundle.main.resourceURL) {
            let file = fileName as NSString
            return Bundle.module.url(
                forResource: file.deletingPathExtension,
                withExtension: file.pathExtension,
                subdirectory: "Resources/DocumentRenderer"
            )
        }
    }

    static func url(
        named fileName: String,
        bundledResourceRoot: URL?,
        packageResource: () -> URL?
    ) throws -> URL {
        let bundledURL = bundledResourceRoot?
            .appendingPathComponent("DocumentRenderer/\(fileName)")
        if let bundledURL {
            if FileManager.default.fileExists(atPath: bundledURL.path) {
                return bundledURL
            }
        }
        if let packageURL = packageResource() {
            return packageURL
        }
        throw CocoaError(.fileNoSuchFile)
    }
}
