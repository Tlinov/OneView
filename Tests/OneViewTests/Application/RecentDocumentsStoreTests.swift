import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing

@MainActor
struct RecentDocumentsStoreTests {
    @Test func storesMissingPathsWithoutFilesystemWorkAndMovesReopenedFilesToTheFront() throws {
        let suite = "oneview-recent-tests-\(UUID().uuidString)"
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

    @Test func fileMutationReplacesMovedPathsAndRemovesKnownDeadPaths() throws {
        let suite = "oneview-recent-mutation-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecentDocumentsStore(defaults: defaults)
        let source = URL(fileURLWithPath: "/unmounted/source.png")
        let destination = URL(fileURLWithPath: "/unmounted/destination.png")
        let sibling = URL(fileURLWithPath: "/unmounted/sibling.pdf")
        let target = FileMutationTarget(
            asset: ImageAsset(url: source),
            browsingSessionID: UUID()
        )
        store.note(sibling)
        store.note(source)

        store.apply(.moved(target, destinationURL: destination))
        #expect(store.urls == [destination, sibling])

        let movedTarget = FileMutationTarget(
            asset: target.asset.moved(to: destination),
            browsingSessionID: target.browsingSessionID
        )
        store.apply(.removed(movedTarget))
        #expect(store.urls == [sibling])
    }
}
