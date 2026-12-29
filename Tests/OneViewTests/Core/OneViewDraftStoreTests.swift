import Darwin
import Foundation
@testable import OneView
import Testing

/// These tests start fresh SwiftPM hosts. Keep their process launches sequential
/// while the rest of the core target exercises concurrent work.
@Suite(.serialized)
struct OneViewDraftStoreTests {
    private func directory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    @Test func crashBeforeAutosaveRetainsExactAcceptedDeltas() async throws {
        let env = ProcessInfo.processInfo.environment
        if let location = env["ONEVIEW_DRAFT_TEST_DIRECTORY"], let phase = env["ONEVIEW_DRAFT_TEST_PHASE"] {
            let folder = URL(fileURLWithPath: location, isDirectory: true)
            switch phase {
            case "edit": try await Self.writeAndStop(folder: folder)
            case "reopen":
                let reopened = OneViewDraftStore(directory: folder, profileID: "test")
                guard try await reopened.interruptedDrafts().first?.source == "two\r\n🌗!" else { _exit(70) }
                _exit(74)
            case "writing", "replaced": try await Self.interruptWriter(in: folder, replaced: phase == "replaced")
            default: break
            }
            _exit(70)
        }
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("A.md")
        try Data("one\r\n🌗".utf8).write(to: source)
        try await runChild(in: folder, phase: "edit", expected: 73)
        try await runChild(in: folder, phase: "reopen", expected: 74)
        let store = OneViewDraftStore(directory: folder, profileID: "test")
        let drafts = try await store.interruptedDrafts()
        let draft = try #require(drafts.first)
        #expect(await store.originalStatus(of: draft) == .changedOrMissing)
        #expect(draft.source == "two\r\n🌗!")
        #expect(draft.revision == 2)
        #expect(try String(contentsOf: source, encoding: .utf8) == "external")
        let restarted = OneViewDraftStore(directory: folder, profileID: "test")
        #expect(try await restarted.interruptedDrafts().first?.source == draft.source)
        await #expect(throws: (any Error).self) { try await restarted.saveCopy(of: draft, to: source) }
        let copy = folder.appendingPathComponent("copy.md")
        try await restarted.saveCopy(of: draft, to: copy)
        #expect(try Data(contentsOf: copy) == Data("two\r\n🌗!".utf8))
        #expect(try String(contentsOf: source, encoding: .utf8) == "external")
        #expect(try await store.pendingDrafts().isEmpty)
    }

    @MainActor private static func writeAndStop(folder: URL) async throws {
        let url = folder.appendingPathComponent("A.md")
        let store = OneViewDraftStore(directory: folder, profileID: "test")
        let loaded = try await TextDocumentLoader.loadDocument(url)
        let document = EditableTextDocument(url: url, format: .markdown, source: loaded.source,
                                            fileSnapshot: loaded.fileSnapshot, draftStore: store)
        await document.prepareForEditing()
        let edits = try #require(TextDocumentEdit.decode([["from": 0, "to": 3, "insert": "two"]]))
        let more = try #require(TextDocumentEdit.decode([["from": 7, "to": 7, "insert": "!"]]))
        guard document.apply(edits, composing: false), document.apply(more, composing: false),
              await document.awaitRecoveryWrites(), document.protectedRevision == 2 else { _exit(70) }
        try Data("external".utf8).write(to: url, options: .atomic)
        // Bypass process teardown, ARC, timers and normal window close.
        _exit(73)
    }

    @Test(arguments: [false, true])
    func interruptWriterBeforeOrAfterReplacement(replaced: Bool) async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appendingPathComponent("page.txt")
        let encoding = TextDocumentLoader.TextEncoding.utf16LittleEndian(hasBOM: true)
        try encoding.encode("abc").write(to: original)
        try await runChild(in: folder, phase: replaced ? "replaced" : "writing", expected: 75)
        let store = OneViewDraftStore(directory: folder, profileID: "test")
        let draft = try #require(try await store.pendingDrafts().first)
        #expect(draft.source == "абв\r\n🌗")
        let status = await store.originalStatus(of: draft)
        #expect(status == (replaced ? .alreadySaved : .unchanged))
        let interrupted = try await store.interruptedDrafts()
        #expect(interrupted.count == (replaced ? 0 : 1))
        if !replaced {
            let copy = folder.appendingPathComponent("recovered.txt")
            try await store.saveCopy(of: draft, to: copy)
            #expect(try Data(contentsOf: copy) == encoding.encode(draft.source))
        }
        #expect(try Data(contentsOf: original) == encoding.encode(replaced ? draft.source : "abc"))
        #expect(try await store.pendingDrafts().isEmpty)
    }

    @MainActor private static func interruptWriter(in folder: URL, replaced: Bool) async throws {
        let url = folder.appendingPathComponent("page.txt")
        let file = try await TextDocumentLoader.loadDocument(url)
        let store = OneViewDraftStore(directory: folder, profileID: "test")
        let document = EditableTextDocument(
            url: url, format: file.format, source: file.source,
            fileSnapshot: file.fileSnapshot, draftStore: store
        ) { source, target in
            if replaced {
                _ = try await TextDocumentLoader.save(source, to: target, replacing: file.fileSnapshot)
            } else {
                let staged = folder.appendingPathComponent("partial.tmp")
                try file.fileSnapshot.encoding.encode(source).prefix(4).write(to: staged)
            }
            _exit(75)
        }
        document.replaceSource("абв\r\n🌗", composing: true)
        guard await document.awaitRecoveryWrites() else { _exit(70) }
        _ = await document.flush()
    }

    @Test @MainActor func olderExportCannotClearNewerEditsAndProfilesAreIsolated() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("note.txt")
        let store = OneViewDraftStore(directory: folder, profileID: "one")
        let other = OneViewDraftStore(directory: folder, profileID: "two")
        let first = EditableTextDocument(url: source, format: .source(.plain), source: "", draftStore: store)
        let second = EditableTextDocument(url: source, format: .source(.plain), source: "", draftStore: store)
        first.replaceSource("first")
        #expect(await first.awaitRecoveryWrites())
        let old = try #require(try await store.pendingDrafts().first)
        let peer = OneViewDraftStore(directory: folder, profileID: "one")
        #expect(try await peer.interruptedDrafts().isEmpty)
        await #expect(throws: (any Error).self) { try await peer.discard(old) }
        try await peer.saveCopy(of: old, to: folder.appendingPathComponent("active-copy.txt"))
        #expect(try await peer.pendingDrafts().count == 1)
        second.replaceSource("other window")
        first.replaceSource("second")
        #expect(await second.awaitRecoveryWrites())
        #expect(await first.awaitRecoveryWrites())
        try await store.discard(old)
        #expect(try await store.interruptedDrafts().isEmpty)
        #expect(try await other.pendingDrafts().isEmpty)
        #expect(try await store.pendingDrafts().map(\.source).sorted() == ["other window", "second"])
        #expect(await first.discardDraft())
        #expect(try await store.pendingDrafts().map(\.source) == ["other window"])
    }

    @Test @MainActor func verifiedOriginalClearsOnlyItsDraft() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("original.txt")
        try Data("first".utf8).write(to: url)
        let store = OneViewDraftStore(directory: folder, profileID: "test")
        let file = try await TextDocumentLoader.loadDocument(url)
        let document = EditableTextDocument(url: url, format: file.format,
                                            source: file.source, fileSnapshot: file.fileSnapshot, draftStore: store)
        document.replaceSource("second")
        #expect(await document.flush())
        #expect(try await store.pendingDrafts().isEmpty)
        let edit = try #require(TextDocumentEdit.decode([["from": 6, "to": 6, "insert": "!"]]))
        #expect(document.apply(edit, composing: true))
        #expect(await document.awaitRecoveryWrites())
        #expect(try await store.pendingDrafts().first?.source == "second!")
        try Data("second!".utf8).write(to: url)
        let restart = OneViewDraftStore(directory: folder, profileID: "test")
        #expect(try await restart.interruptedDrafts().isEmpty)
        #expect(try await restart.pendingDrafts().count == 1)
        #expect(await document.discardDraft())
        #expect(try await restart.pendingDrafts().isEmpty)
    }

    @Test func aFailedAppendKeepsThePreviousRevisionAndIsolatesDamagedDrafts() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = OneViewDraftStore(directory: folder, profileID: "test")
        let good = UUID()
        let bad = UUID()
        let base = OneViewDraftStore.Transaction(
            url: folder.appendingPathComponent("gone.md"), baseline: "last good", edits: [],
            fingerprint: nil, encoding: nil
        )
        try await store.append(base, id: good, revision: 1)
        let edit = try #require(TextDocumentEdit.decode([["from": 42, "to": 42, "insert": "!"]]))
        let delta = OneViewDraftStore.Transaction(
            url: base.url, baseline: nil, edits: edit, fingerprint: nil, encoding: nil
        )
        await #expect(throws: (any Error).self) { try await store.append(delta, id: good, revision: 3) }
        try await store.append(base, id: bad, revision: 1)
        try await store.append(delta, id: bad, revision: 2)
        await store.detach(good)
        await store.detach(bad)
        let report = try await store.recovery()
        #expect(report.unreadableCount == 1)
        #expect(report.drafts.count == 1)
        let recovered = try #require(report.drafts.first)
        #expect(recovered.id == good && recovered.revision == 1 && recovered.source == "last good")
        #expect(!FileManager.default.fileExists(atPath: base.url.path))
    }

    @Test @MainActor func deniedStorageDoesNotClaimSuccessOrLoseText() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("block")
        try Data().write(to: url)
        let store = OneViewDraftStore(directory: url, profileID: "test")
        let document = EditableTextDocument(url: url, format: .markdown, source: "", draftStore: store)
        document.replaceSource("rescue")
        #expect(await !document.awaitRecoveryWrites())
        #expect(document.protectedRevision == nil)
        #expect(document.recoveryError != nil)
        #expect(document.source == "rescue")
        let copy = folder.appendingPathComponent("copy")
        #expect(try await document.saveCopy(to: copy))
        #expect(try String(contentsOf: copy, encoding: .utf8) == "rescue")
    }
}

/// Swift Testing's exit-test runner strips DYLD_INSERT_LIBRARIES. Reuse the
/// SwiftPM test host with its original environment so the child is instrumented
/// from process startup, including when the parent runs under Thread Sanitizer.
private func runChild(in folder: URL, phase: String, expected: Int32) async throws {
    let process = Process()
    let executable = try #require(Bundle.main.executableURL)
    let arguments = ProcessInfo.processInfo.arguments
    let index = try #require(arguments.firstIndex(of: "--test-bundle-path"))
    try #require(arguments.indices.contains(index + 1))
    let bundle = arguments[index + 1]
    process.executableURL = executable
    process.arguments = [
        "--test-bundle-path", bundle, "--no-parallel", "--filter",
        "OneViewDraftStoreTests/crashBeforeAutosaveRetainsExactAcceptedDeltas",
        bundle, "--testing-library", "swift-testing",
    ]
    var environment = ProcessInfo.processInfo.environment
    // The test host unsets the loader variable after startup. Reuse the
    // exact runtime that is already instrumenting the parent process.
    for image in 0 ..< _dyld_image_count() {
        guard let path = _dyld_get_image_name(image) else { continue }
        let library = String(cString: path)
        if library.hasSuffix("/libclang_rt.tsan_osx_dynamic.dylib") {
            environment["DYLD_INSERT_LIBRARIES"] = library
        }
    }
    environment["ONEVIEW_DRAFT_TEST_DIRECTORY"] = folder.path
    environment["ONEVIEW_DRAFT_TEST_PHASE"] = phase
    process.environment = environment
    process.standardOutput = FileHandle.nullDevice
    let status: Int32 = try await withCheckedThrowingContinuation { completion in
        process.terminationHandler = { completion.resume(returning: $0.terminationStatus) }
        do { try process.run() } catch { completion.resume(throwing: error) }
    }
    try #require(process.terminationReason == .exit)
    try #require(status == expected)
}
