import Foundation
@testable import Imagen
import Testing

@MainActor
struct RecentDocumentsStoreTests {
    @Test func storesMissingPathsWithoutFilesystemWorkAndMovesReopenedFilesToTheFront() throws {
        let suite = "imagen-recent-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecentDocumentsStore(defaults: defaults)
        let first = URL(fileURLWithPath: "/unmounted/first.png")
        let second = URL(fileURLWithPath: "/unmounted/second.pdf")

        store.note(first)
        store.note(second)
        store.note(first)

        #expect(store.urls == [first, second])
    }
}
