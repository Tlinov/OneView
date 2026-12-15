import Foundation

enum DocumentRendererResource {
    static func url(named fileName: String) throws -> URL {
        let file = fileName as NSString
        if let packageURL = OneViewResourceBundle.shared.url(
            forResource: file.deletingPathExtension,
            withExtension: file.pathExtension,
            subdirectory: "DocumentRenderer"
        ) {
            return packageURL
        }
        throw CocoaError(.fileNoSuchFile)
    }
}
