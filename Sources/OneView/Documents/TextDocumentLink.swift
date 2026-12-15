import Foundation

package struct TextDocumentLink {
    package enum Kind: String { case document, wiki, heading }
    package enum Intent { case open, reveal }
    package let intent: Intent
    package let kind: Kind
    package let value: String

    package init(kind: Kind, value: String, intent: Intent = .open) {
        self.intent = intent
        self.kind = kind
        self.value = value
    }

    package struct Destination {
        package let url: URL
        package let heading: String?
    }

    package func destinations(from document: URL) async -> [Destination] {
        if kind == .heading { return [Destination(url: document, heading: value)] }
        let parts = value.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = parts.first.map(String.init) ?? ""
        let path = rawPath.removingPercentEncoding ?? rawPath
        let heading = parts.count == 2 ? String(parts[1]) : nil
        guard !path.isEmpty else { return [Destination(url: document, heading: heading)] }
        let root = document.deletingLastPathComponent()
        let worker = Task.detached(priority: .userInitiated) {
            let urls = kind == .wiki ? Self.notes(named: path, in: root) : Self.relativeFile(path, in: root)
            return urls.map { Destination(url: $0, heading: heading) }
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    private static func relativeFile(_ path: String, in root: URL) -> [URL] {
        let url: URL
        if path.hasPrefix("file:") {
            guard let file = URL(string: path), file.isFileURL else { return [] }
            let directory = root.resolvingSymlinksInPath()
            guard file.resolvingSymlinksInPath().isSameOrDescendant(of: directory) else { return [] }
            url = file
        } else {
            let expanded = NSString(string: path).expandingTildeInPath
            url = URL(fileURLWithPath: expanded, relativeTo: root)
        }
        let target = url.standardizedFileURL
        return target.isExistingRegularOpenableFile ? [target] : []
    }

    private static func notes(named name: String, in root: URL) -> [URL] {
        let filename = (name as NSString).pathExtension.isEmpty ? name + ".md" : name
        let local = root.appendingPathComponent(filename).standardizedFileURL
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        guard local.resolvingSymlinksInPath().isSameOrDescendant(of: resolvedRoot) else { return [] }
        if local.isExistingRegularOpenableFile { return [local] }
        guard !filename.contains("/"), let entries = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        var matches: [URL] = []
        for case let url as URL in entries {
            if Task.isCancelled { return [] }
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                entries.skipDescendants()
                continue
            }
            if url.lastPathComponent.localizedCaseInsensitiveCompare(filename) == .orderedSame,
               url.isExistingRegularOpenableFile { matches.append(url.standardizedFileURL) }
        }
        return matches.sorted { $0.path < $1.path }
    }
}
