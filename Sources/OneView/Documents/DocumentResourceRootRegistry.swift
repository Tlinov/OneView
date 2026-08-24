import Foundation

final class DocumentResourceRootRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var roots: [String: EmbeddedDocumentResourceRoot] = [:]

    func register(_ root: EmbeddedDocumentResourceRoot?, for documentID: String) {
        lock.withLock {
            roots[documentID] = root
        }
    }

    func remove(documentIDs: Set<String>) {
        lock.withLock {
            for documentID in documentIDs {
                roots[documentID] = nil
            }
        }
    }

    func root(for documentID: String) -> EmbeddedDocumentResourceRoot? {
        lock.withLock { roots[documentID] }
    }
}
