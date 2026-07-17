import Foundation

struct FolderCatalog {
    let assets: [ImageAsset]

    init(
        containing selectedURL: URL,
        fileManager: FileManager = .default,
        isCancelled: () -> Bool = { false }
    ) {
        let selectedURL = selectedURL.standardizedFileURL
        let folder = selectedURL.deletingLastPathComponent()
        let urls =
            (try? fileManager.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            )) ?? [selectedURL]

        guard !isCancelled() else {
            assets = []
            return
        }

        var accepted: [URL] = []
        accepted.reserveCapacity(urls.count)
        for url in urls {
            guard !isCancelled() else {
                assets = []
                return
            }
            let standardizedURL = url.standardizedFileURL
            guard !standardizedURL.hasDirectoryPath, MediaFormatPolicy.accepts(standardizedURL) else {
                continue
            }
            accepted.append(standardizedURL)
        }

        guard !isCancelled() else {
            assets = []
            return
        }
        let acceptsSelected =
            !accepted.contains(selectedURL)
                && !selectedURL.hasDirectoryPath
                && MediaFormatPolicy.accepts(selectedURL)
        if acceptsSelected {
            accepted.append(selectedURL)
        }

        var discovered: [ImageAsset] = []
        discovered.reserveCapacity(accepted.count)
        for url in Set(accepted) {
            guard !isCancelled() else {
                assets = []
                return
            }
            discovered.append(ImageAsset(url: url))
        }
        assets = discovered.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
