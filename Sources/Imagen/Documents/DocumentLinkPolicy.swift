import Foundation
import UniformTypeIdentifiers

enum DocumentLinkAction: Equatable {
    case openExternal(URL)
    case revealInFinder(URL)
}

enum DocumentLinkPolicy {
    static func action(for url: URL, documentRoot: URL?) -> DocumentLinkAction? {
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto":
            .openExternal(url)
        case "file":
            isLocalDocumentLink(url, inside: documentRoot)
                ? .revealInFinder(url.standardizedFileURL)
                : nil
        default:
            nil
        }
    }

    static func action(
        forPath authoredPath: String,
        relativeTo documentRoot: URL?
    ) -> DocumentLinkAction? {
        guard let documentRoot, !authoredPath.isEmpty else { return nil }

        let expandedPath = NSString(string: authoredPath).expandingTildeInPath
        let target = expandedPath.hasPrefix("/")
            ? URL(fileURLWithPath: expandedPath)
            : documentRoot.appendingPathComponent(expandedPath)
        let standardizedTarget = target.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardizedTarget.path) else { return nil }
        return .revealInFinder(standardizedTarget)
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
