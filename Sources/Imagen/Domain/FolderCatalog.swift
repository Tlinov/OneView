import Foundation

struct FolderCatalog {
    let assets: [ImageAsset]

    init(containing selectedURL: URL, fileManager: FileManager = .default) {
        let selectedURL = selectedURL.standardizedFileURL
        let folder = selectedURL.deletingLastPathComponent()
        let urls = (try? fileManager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )) ?? [selectedURL]

        var accepted = urls
            .map(\.standardizedFileURL)
            .filter { !$0.hasDirectoryPath && MediaFormatPolicy.accepts($0) }

        let acceptsSelected = !accepted.contains(selectedURL)
            && !selectedURL.hasDirectoryPath
            && MediaFormatPolicy.accepts(selectedURL)
        if acceptsSelected {
            accepted.append(selectedURL)
        }

        assets = Array(Set(accepted))
            .map(ImageAsset.init(url:))
            .sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
    }
}
