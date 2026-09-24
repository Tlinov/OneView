import Foundation
@testable import OneView
import Testing

@MainActor
struct PDFReadingPositionStoreTests {
    @Test func storeIsBoundedAndPersistsOnlyValidMatchingPositions() throws {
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
