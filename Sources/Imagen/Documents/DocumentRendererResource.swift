import Foundation

enum DocumentRendererResource {
    static func javaScript(named name: String) throws -> String {
        try String(contentsOf: url(named: "\(name).js"), encoding: .utf8)
    }

    static func url(named fileName: String) throws -> URL {
        let bundledURL = Bundle.main.resourceURL?
            .appendingPathComponent("DocumentRenderer/\(fileName)")
        let file = fileName as NSString
        let packageURL = Bundle.module.url(
            forResource: file.deletingPathExtension,
            withExtension: file.pathExtension,
            subdirectory: "Resources/DocumentRenderer"
        )
        guard let url = bundledURL.flatMap({
            FileManager.default.fileExists(atPath: $0.path) ? $0 : nil
        }) ?? packageURL else {
            throw CocoaError(.fileNoSuchFile)
        }
        return url
    }
}
