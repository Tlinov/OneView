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
        var entries: [(url: URL, name: String)] = []
        entries.reserveCapacity(candidates.count)
        for candidate in candidates where policy.includes(candidate.url, category: candidate.category) {
            entries.append((candidate.url, candidate.url.lastPathComponent))
        }
        entries.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        assets = entries.map { ImageAsset(url: $0.url) }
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
            guard !url.hasDirectoryPath, let category = MediaFormatPolicy.category(for: url),
                  (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true
            else { continue }
            // FileManager may enumerate /var as /private/var. Match the same
            // normalized paths as the selection without resolving file symlinks.
            let entry = url.standardizedFileURL
            containsSelected = containsSelected || entry == selectedURL
            discovered.append(Candidate(url: entry, category: category))
        }

        guard !isCancelled() else {
            return nil
        }
        guard !containsSelected, !selectedURL.hasDirectoryPath,
              let category = MediaFormatPolicy.category(for: selectedURL),
              (try? selectedURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true
        else { return discovered }
        discovered.append(Candidate(url: selectedURL, category: category))
        return discovered
    }
}
