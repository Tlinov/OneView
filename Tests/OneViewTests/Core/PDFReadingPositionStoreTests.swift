import Foundation
@testable import OneView
import Testing

@MainActor
struct PDFReadingPositionStoreTests {
    @Test func storeIsBoundedAndPersistsOnlyValidMatchingPositions() async throws {
        let suite = "oneview-pdf-memory-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = PDFReadingPositionStore(defaults: defaults)
        let position = PDFReadingPosition(pageIndex: 2, normalizedX: 0.25, normalizedY: 0.75, scale: 2)
        for index in 0 ..< 102 {
            let url = directory.appendingPathComponent("\(index).pdf")
            try Data("fixture".utf8).write(to: url)
            store.remember(position, for: url, fingerprint: FileContentFingerprint.make(for: url))
            // Each document is a separate user action. Let other main-actor work proceed between writes.
            await Task.yield()
        }
        let restarted = PDFReadingPositionStore(defaults: defaults)
        let first = directory.appendingPathComponent("0.pdf")
        let last = directory.appendingPathComponent("101.pdf")
        #expect(restarted.position(for: first, fingerprint: FileContentFingerprint.make(for: first)) == nil)
        #expect(restarted.position(for: last, fingerprint: FileContentFingerprint.make(for: last)) == position)
        restarted.remember(
            PDFReadingPosition(pageIndex: 0, normalizedX: .nan, normalizedY: 0, scale: 1),
            for: last,
            fingerprint: FileContentFingerprint.make(for: last)
        )
        #expect(restarted.position(for: last, fingerprint: FileContentFingerprint.make(for: last)) == position)
        try Data("changed".utf8).write(to: last)
        #expect(restarted.position(for: last, fingerprint: FileContentFingerprint.make(for: last)) == nil)
    }

    @Test func onlyAnUnchangedMostRecentPositionSkipsPersistence() throws {
        let suite = "oneview-pdf-updates-\(UUID().uuidString)"
        let defaults = try #require(CountingPositionDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let first = directory.appendingPathComponent("first.pdf")
        let second = directory.appendingPathComponent("second.pdf")
        try Data("first".utf8).write(to: first)
        try Data("second".utf8).write(to: second)
        let store = PDFReadingPositionStore(defaults: defaults)
        let position = PDFReadingPosition(pageIndex: 2, normalizedX: 0.25, normalizedY: 0.75, scale: 2)
        let key = FileContentFingerprint.make(for: first)
        store.remember(position, for: first, fingerprint: key)
        store.remember(position, for: first, fingerprint: key)
        store.forget(second)
        #expect(defaults.writes == 1)
        store.remember(position, for: second, fingerprint: FileContentFingerprint.make(for: second))
        store.remember(position, for: first, fingerprint: key)
        #expect(defaults.writes == 3)
        let updated = PDFReadingPosition(pageIndex: 3, normalizedX: 0.25, normalizedY: 0.75, scale: 2)
        store.remember(updated, for: first, fingerprint: key)
        #expect(defaults.writes == 4)
        #expect(PDFReadingPositionStore(defaults: defaults).position(for: first, fingerprint: key) == updated)
        try Data("replaced".utf8).write(to: first, options: .atomic)
        store.remember(position, for: first, fingerprint: key)
        #expect(defaults.writes == 4)
        let newKey = FileContentFingerprint.make(for: first)
        store.remember(updated, for: first, fingerprint: newKey)
        #expect(defaults.writes == 5)
        let restarted = PDFReadingPositionStore(defaults: defaults)
        #expect(restarted.position(for: first, fingerprint: key) == nil)
        #expect(restarted.position(for: first, fingerprint: newKey) == updated)
    }

    @Test func renamePreservesTheSameContentButNeverBlessesAnExternalModification() throws {
        let suite = "oneview-pdf-rename-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).pdf")
        let target = source.appendingPathExtension("renamed.pdf")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: target)
        }
        try Data("fixture".utf8).write(to: source)
        let position = PDFReadingPosition(pageIndex: 1, normalizedX: 0.5, normalizedY: 0.5, scale: 2)
        let store = PDFReadingPositionStore(defaults: defaults)
        store.remember(position, for: source, fingerprint: FileContentFingerprint.make(for: source))
        try FileManager.default.moveItem(at: source, to: target)
        store.rename(from: source, to: target)
        #expect(store.position(for: target, fingerprint: FileContentFingerprint.make(for: target)) == position)
        try Data("different contents".utf8).write(to: target)
        try FileManager.default.moveItem(at: target, to: source)
        store.rename(from: target, to: source)
        #expect(store.position(for: source, fingerprint: FileContentFingerprint.make(for: source)) == nil)
        store.forget(source)
        #expect(PDFReadingPositionStore(defaults: defaults).position(
            for: source,
            fingerprint: FileContentFingerprint.make(for: source)
        ) == nil)
    }
}

private final class CountingPositionDefaults: UserDefaults {
    private(set) var writes = 0

    override func set(_ value: Any?, forKey key: String) {
        writes += 1
        super.set(value, forKey: key)
    }
}
