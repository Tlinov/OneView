import Foundation
@testable import Imagen
import Testing

struct EditableTextDocumentLifecycleTests {
    @MainActor
    @Test func frozenTransitionDocumentRejectsLateEditorCallbacks() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-text-freeze-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("# Before".utf8).write(to: url)
        let loaded = try await TextDocumentLoader.loadDocument(url)
        let document = EditableTextDocument(
            url: url,
            format: loaded.format,
            source: loaded.source,
            fileSnapshot: loaded.fileSnapshot
        )
        document.replaceSource("# Flushed")
        #expect(await document.flush())
        #expect(document.freezeForTransition())

        document.replaceSource("# Late NSText callback")
        document.replaceDocumentSource("# Late WK callback")
        document.save()

        #expect(document.source == "# Flushed")
        #expect(document.saveState == .saved)
        #expect(!document.acceptsEdits)
        #expect(try String(contentsOf: url, encoding: .utf8) == "# Flushed")
    }

    @MainActor
    @Test func saveWritesAreSerializedAndOnlyLatestCompletionOwnsState() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-text-ordered-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("# Before".utf8).write(to: url)
        let writer = HoldingTextWriter()
        let document = EditableTextDocument(
            url: url,
            format: .markdown,
            source: "# Before",
            writer: { snapshot, url in try await writer.write(snapshot, to: url) }
        )

        document.replaceSource("# First")
        document.save()
        await writer.waitForFirstWriteToPause()
        document.replaceSource("# Second")
        document.save()

        await writer.releaseFirstWrite()
        #expect(await document.flush())
        #expect(await writer.snapshots == ["# First", "# Second"])
        #expect(try String(contentsOf: url, encoding: .utf8) == "# Second")
        #expect(document.saveState == .saved)
    }
}

private actor HoldingTextWriter {
    private var recordedSnapshots: [String] = []
    private var firstWritePaused = false
    private var firstWriteStarted: CheckedContinuation<Void, Never>?
    private var firstWriteRelease: CheckedContinuation<Void, Never>?

    var snapshots: [String] {
        recordedSnapshots
    }

    func write(_ snapshot: String, to url: URL) async throws {
        recordedSnapshots.append(snapshot)
        if recordedSnapshots.count == 1 {
            firstWritePaused = true
            firstWriteStarted?.resume()
            firstWriteStarted = nil
            await withCheckedContinuation { continuation in
                firstWriteRelease = continuation
            }
        }
        try Data(snapshot.utf8).write(to: url, options: .atomic)
    }

    func waitForFirstWriteToPause() async {
        guard !firstWritePaused else { return }
        await withCheckedContinuation { continuation in
            firstWriteStarted = continuation
        }
    }

    func releaseFirstWrite() {
        firstWriteRelease?.resume()
        firstWriteRelease = nil
    }
}
