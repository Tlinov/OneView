import Foundation

package struct FolderCatalog {
    package struct Candidate {
        package let url: URL
        package let category: FileCategory

        package init(url: URL, category: FileCategory) {
            self.url = url
            self.category = category
        }
    }

    package let assets: [ImageAsset]

    package init(
        selectedURL: URL,
        candidates: [Candidate],
        mode: FolderNavigationMode,
        assignedExtensions: Set<String>
    ) {
        let selectedURL = selectedURL.standardizedFileURL
        let selectedCategory = MediaFormatPolicy.category(for: selectedURL)
        let policy = FolderNavigationPolicy(
            mode: mode,
            selectedCategory: selectedCategory,
            assignedExtensions: assignedExtensions
        )
        assets = candidates
            .filter { policy.includes($0.url, category: $0.category) }
            .map {
                (
                    asset: ImageAsset(url: $0.url),
                    name: $0.url.lastPathComponent
                )
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map(\.asset)
    }

    static func candidates(
        containing selectedURL: URL,
        fileManager: FileManager = .default,
        isCancelled: () -> Bool = { false }
    ) -> [Candidate]? {
        let selectedURL = selectedURL.standardizedFileURL
        let folder = selectedURL.deletingLastPathComponent()
        let siblings = (try? fileManager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var discovered: [Candidate] = []
        discovered.reserveCapacity(siblings.count)
        var containsSelected = false

        for url in siblings {
            guard !isCancelled() else {
                return nil
            }
            let standardizedURL = url.standardizedFileURL
            let isDirectory = try? url.resourceValues(forKeys: [.isDirectoryKey])
                .isDirectory
            guard isDirectory != true,
                  !standardizedURL.hasDirectoryPath,
                  let category = MediaFormatPolicy.category(for: standardizedURL)
            else {
                continue
            }
            containsSelected = containsSelected || standardizedURL == selectedURL
            discovered.append(Candidate(url: standardizedURL, category: category))
        }

        guard !isCancelled() else {
            return nil
        }
        guard !containsSelected, !selectedURL.hasDirectoryPath else {
            return discovered
        }
        if let category = MediaFormatPolicy.category(for: selectedURL) {
            discovered.append(Candidate(url: selectedURL, category: category))
        }
        return discovered
    }
}
