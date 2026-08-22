import Foundation

struct FolderCatalog {
    struct Candidate {
        let url: URL
        let category: FileCategory
    }

    let assets: [ImageAsset]

    init(
        containing selectedURL: URL,
        fileManager: FileManager = .default,
        isCancelled: () -> Bool = { false }
    ) {
        self.init(
            selectedURL: selectedURL,
            candidates: Self.candidates(
                containing: selectedURL,
                fileManager: fileManager,
                isCancelled: isCancelled
            ) ?? [],
            mode: .allSupported,
            assignedExtensions: []
        )
    }

    init(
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
            .map { ImageAsset(url: $0.url) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func candidates(
        containing selectedURL: URL,
        fileManager: FileManager = .default,
        isCancelled: () -> Bool = { false }
    ) -> [Candidate]? {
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
        var discovered: [Candidate] = []
        var containsSelected = false

        while let url = enumerator?.nextObject() as? URL {
            guard !isCancelled() else {
                return nil
            }
            let standardizedURL = url.standardizedFileURL
            guard !standardizedURL.hasDirectoryPath,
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
