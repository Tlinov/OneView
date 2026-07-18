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
        let enumerator = fileManager.enumerator(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [
                .skipsHiddenFiles,
                .skipsPackageDescendants,
                .skipsSubdirectoryDescendants,
            ]
        )
        var discovered: [ImageAsset] = []
        var containsSelected = false

        while let url = enumerator?.nextObject() as? URL {
            guard !isCancelled() else {
                assets = []
                return
            }
            let standardizedURL = url.standardizedFileURL
            guard !standardizedURL.hasDirectoryPath, MediaFormatPolicy.accepts(standardizedURL) else {
                continue
            }
            containsSelected = containsSelected || standardizedURL == selectedURL
            discovered.append(ImageAsset(url: standardizedURL))
        }

        guard !isCancelled() else {
            assets = []
            return
        }
        let acceptsSelected =
            !containsSelected
                && !selectedURL.hasDirectoryPath
                && MediaFormatPolicy.accepts(selectedURL)
        if acceptsSelected {
            discovered.append(ImageAsset(url: selectedURL))
        }

        assets = discovered.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
