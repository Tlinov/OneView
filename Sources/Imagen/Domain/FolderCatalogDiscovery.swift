import Foundation

protocol FolderCatalogDiscovering: Sendable {
    func discover(containing selectedURL: URL) async -> FolderCatalog
}

struct FolderCatalogDiscovery: FolderCatalogDiscovering {
    func discover(containing selectedURL: URL) async -> FolderCatalog {
        await Task.detached(priority: .utility) {
            FolderCatalog(containing: selectedURL)
        }.value
    }
}
