import Foundation
import UniformTypeIdentifiers

enum DocumentLinkPolicy {
    static func canOpen(_ url: URL, documentRoot: URL?) -> Bool {
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto":
            true
        case "file":
            isLocalDocumentLink(url, inside: documentRoot)
        default:
            false
        }
    }

    private static func isLocalDocumentLink(_ url: URL, inside root: URL?) -> Bool {
        guard let root else { return false }

        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let target = url.standardizedFileURL.resolvingSymlinksInPath()
        guard target.isInsideDirectory(resolvedRoot) else { return false }
        guard MediaFormatPolicy.accepts(target) else { return false }

        return target.isExistingRegularOpenableFile
    }
}

private extension URL {
    func isInsideDirectory(_ directory: URL) -> Bool {
        let directoryPath = directory.path
        let targetPath = path
        return targetPath == directoryPath || targetPath.hasPrefix(directoryPath + "/")
    }

    var isExistingRegularOpenableFile: Bool {
        guard let values = try? resourceValues(forKeys: [
            .contentTypeKey,
            .isExecutableKey,
            .isPackageKey,
            .isRegularFileKey,
        ]) else { return false }

        return values.isRegularFile == true
            && values.isPackage != true
            && values.isExecutable != true
            && values.contentType?.conforms(to: .script) != true
            && values.contentType?.conforms(to: .executable) != true
            && values.contentType?.conforms(to: .application) != true
    }
}
