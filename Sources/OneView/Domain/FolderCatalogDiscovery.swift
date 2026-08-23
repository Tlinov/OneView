import Foundation

package protocol FolderCatalogDiscovering: Sendable {
    func discover(
        containing selectedURL: URL,
        behavior: ViewerBehaviorSnapshot
    ) async throws -> FolderCatalog
}

package struct FolderCatalogDiscovery: FolderCatalogDiscovering {
    package typealias AssignmentResolver = @Sendable (_ representativeURLs: [URL]) async -> Set<String>
    package typealias CatalogBuilder = @Sendable (
        _ selectedURL: URL,
        _ behavior: ViewerBehaviorSnapshot
    ) async throws -> FolderCatalog

    private let resolveAssignments: AssignmentResolver
    private let buildCatalog: CatalogBuilder?

    package init() {
        resolveAssignments = { _ in [] }
        buildCatalog = nil
    }

    package init(
        resolveAssignments: @escaping AssignmentResolver = { _ in [] },
        buildCatalog: CatalogBuilder? = nil
    ) {
        self.resolveAssignments = resolveAssignments
        self.buildCatalog = buildCatalog
    }

    package func discover(
        containing selectedURL: URL,
        behavior: ViewerBehaviorSnapshot
    ) async throws -> FolderCatalog {
        try Task.checkCancellation()
        if let buildCatalog {
            return try await buildCatalog(selectedURL, behavior)
        }

        let worker = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            guard let candidates = FolderCatalog.candidates(
                containing: selectedURL,
                isCancelled: { Task.isCancelled }
            ) else {
                throw CancellationError()
            }
            try Task.checkCancellation()
            return candidates
        }

        return try await withTaskCancellationHandler {
            let candidates = try await worker.value
            try Task.checkCancellation()
            let assignedExtensions: Set<String>
            switch (
                behavior.folderNavigationMode,
                MediaFormatPolicy.category(for: selectedURL)
            ) {
            case let (.systemAssignments, selectedCategory?):
                let representatives = Dictionary(
                    candidates
                        .filter { $0.category != selectedCategory }
                        .map { ($0.url.pathExtension.lowercased(), $0.url) },
                    uniquingKeysWith: { first, _ in first }
                )
                assignedExtensions = await resolveAssignments(
                    representatives.keys.sorted().compactMap { representatives[$0] }
                )
                try Task.checkCancellation()
            default:
                assignedExtensions = []
            }
            return FolderCatalog(
                selectedURL: selectedURL,
                candidates: candidates,
                mode: behavior.folderNavigationMode,
                assignedExtensions: assignedExtensions
            )
        } onCancel: {
            worker.cancel()
        }
    }
}
