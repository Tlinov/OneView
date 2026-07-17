import Foundation

protocol FolderCatalogDiscovering: Sendable {
    func discover(containing selectedURL: URL) async throws -> FolderCatalog
}

struct FolderCatalogDiscovery: FolderCatalogDiscovering {
    typealias CatalogBuilder = @Sendable (_ selectedURL: URL) async throws -> FolderCatalog

    private let buildCatalog: CatalogBuilder

    init(buildCatalog: @escaping CatalogBuilder = Self.defaultCatalogBuilder) {
        self.buildCatalog = buildCatalog
    }

    func discover(containing selectedURL: URL) async throws -> FolderCatalog {
        try Task.checkCancellation()
        let buildCatalog = buildCatalog
        let worker = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let catalog = try await buildCatalog(selectedURL)
            try Task.checkCancellation()
            return catalog
        }

        return try await withTaskCancellationHandler {
            let catalog = try await worker.value
            try Task.checkCancellation()
            return catalog
        } onCancel: {
            worker.cancel()
        }
    }

    private static func defaultCatalogBuilder(selectedURL: URL) async throws -> FolderCatalog {
        FolderCatalog(containing: selectedURL, isCancelled: { Task.isCancelled })
    }
}
