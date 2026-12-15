import Foundation

package protocol FolderCatalogDiscovering: Sendable {
    func discover(
        containing selectedURL: URL,
        behavior: ViewerBehaviorSnapshot
    ) async throws -> FolderCatalog
}

package struct FolderCatalogDiscovery: FolderCatalogDiscovering {
    package typealias AssignmentResolver = @Sendable (_ representativeURLs: [URL]) async -> Set<String>

    private let resolveAssignments: AssignmentResolver

    package init(resolveAssignments: @escaping AssignmentResolver = { _ in [] }) {
        self.resolveAssignments = resolveAssignments
    }

    @concurrent
    package func discover(
        containing selectedURL: URL,
        behavior: ViewerBehaviorSnapshot
    ) async throws -> FolderCatalog {
        try Task.checkCancellation()
        guard let candidates = FolderCatalog.candidates(
            containing: selectedURL, isCancelled: { Task.isCancelled }
        ) else { throw CancellationError() }

        let mode = behavior.folderNavigationMode
        var assignedExtensions: Set<String> = []
        if mode == .systemAssignments, let selectedCategory = MediaFormatPolicy.category(for: selectedURL) {
            var representatives: [String: URL] = [:]
            for candidate in candidates where candidate.category != selectedCategory {
                let key = candidate.url.pathExtension.lowercased()
                if representatives[key] == nil { representatives[key] = candidate.url }
            }
            if !representatives.isEmpty {
                try Task.checkCancellation()
                assignedExtensions = await resolveAssignments(
                    representatives.sorted { $0.key < $1.key }.map(\.value)
                )
            }
        }
        try Task.checkCancellation()
        let catalog = FolderCatalog(
            selectedURL: selectedURL,
            candidates: candidates,
            mode: mode,
            assignedExtensions: assignedExtensions
        )
        try Task.checkCancellation()
        return catalog
    }
}
