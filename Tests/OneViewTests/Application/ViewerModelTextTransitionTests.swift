import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

extension ViewerModelTests {
    @MainActor
    @Test func textNavigationFlushesEditsBeforeChangingFiles() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-transition-\(UUID().uuidString).md")
        try Data("# First".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let loaded = try await TextDocumentLoader.loadDocument(url)
        let document = EditableTextDocument(
            url: url,
            format: loaded.format,
            source: loaded.source,
            fileSnapshot: loaded.fileSnapshot
        )
        let gate = TextDocumentTransitionGate()
        var transitioned = false
        document.replaceSource("# Saved before navigation")

        gate.perform(afterSaving: document) { transitioned = true }
        try await waitUntil { transitioned }

        #expect(try String(contentsOf: url, encoding: .utf8) == "# Saved before navigation")
    }

    @MainActor
    @Test func failedTextSaveKeepsTheDocumentVisible() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-transition-failure-\(UUID().uuidString).md")
        let document = EditableTextDocument(
            url: url,
            format: .markdown,
            source: "# First",
            writer: { _, _ in throw ViewerTextWriterError.failed }
        )
        let gate = TextDocumentTransitionGate()
        var transitioned = false
        document.replaceSource("# Must not be lost")

        gate.perform(afterSaving: document) { transitioned = true }
        try await waitUntil {
            if case .failed = document.saveState { return true }
            return false
        }

        #expect(!transitioned)
        #expect(document.source == "# Must not be lost")
    }

    @MainActor
    func waitUntil(
        timeout: Duration = .seconds(3),
        _ condition: @escaping @MainActor () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while await !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await condition())
    }
}
