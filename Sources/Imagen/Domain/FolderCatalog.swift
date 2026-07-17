import Foundation

struct FolderCatalog {
    let assets: [ImageAsset]

    init(containing selectedURL: URL, fileManager: FileManager = .default) {
        let selectedURL = selectedURL.standardizedFileURL
        let folder = selectedURL.deletingLastPathComponent()
        let keys: [URLResourceKey] = [.isRegularFileKey, .isHiddenKey, .fileSizeKey, .contentModificationDateKey]
        let urls = (try? fileManager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )) ?? [selectedURL]

        var accepted = urls.map(\.standardizedFileURL).filter { url in
            guard ImageFormatPolicy.accepts(url) else { return false }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isHiddenKey])
            return values?.isRegularFile != false && values?.isHidden != true
        }

        if !accepted.contains(selectedURL), ImageFormatPolicy.accepts(selectedURL) {
            accepted.append(selectedURL)
        }

        assets = Array(Set(accepted))
            .map(ImageAsset.init)
            .sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
    }
}
