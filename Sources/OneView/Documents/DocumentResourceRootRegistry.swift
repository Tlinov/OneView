import Foundation

final class DocumentResourceRootRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var roots: [String: EmbeddedDocumentResourceRoot] = [:]

    func register(_ root: EmbeddedDocumentResourceRoot?, for documentID: String) {
        lock.withLock {
            roots[documentID] = root
        }
    }

    func retain(documentIDs: Set<String>) {
        lock.withLock {
            roots = roots.filter { documentIDs.contains($0.key) }
        }
    }

    func root(for documentID: String) -> EmbeddedDocumentResourceRoot? {
        lock.withLock { roots[documentID] }
    }
}
