import Foundation
@testable import OneView
import Testing

struct TextDocumentPersistenceTests {
    @MainActor
    @Test func utf8BOMIsConfirmedAndPreservedAcrossSave() async throws {
        let url = temporaryFile(named: "bom.md")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([0xEF, 0xBB, 0xBF] + Array("# До".utf8)).write(to: url)

        let saved = try await edit("# После", at: url)

        #expect(saved.starts(with: [0xEF, 0xBB, 0xBF]))
        #expect(String(data: Data(saved.dropFirst(3)), encoding: .utf8) == "# После")
    }

    @MainActor
    @Test func utf16LittleEndianBOMRoundTripsAcrossSave() async throws {
        let url = temporaryFile(named: "utf16le.md")
        defer { try? FileManager.default.removeItem(at: url) }
        var original = Data([0xFF, 0xFE])
        try original.append(#require("# Before Ж".data(using: .utf16LittleEndian)))
        try original.write(to: url)

        let saved = try await edit("# After Ю", at: url)

        #expect(saved.starts(with: [0xFF, 0xFE]))
        #expect(
            String(data: Data(saved.dropFirst(2)), encoding: .utf16LittleEndian)
                == "# After Ю"
        )
    }

    @MainActor
    @Test func utf16BigEndianBOMRoundTripsAcrossSave() async throws {
        let url = temporaryFile(named: "utf16be.md")
        defer { try? FileManager.default.removeItem(at: url) }
        var original = Data([0xFE, 0xFF])
        try original.append(#require("# Before Ω".data(using: .utf16BigEndian)))
        try original.write(to: url)

        let saved = try await edit("# After π", at: url)

        #expect(saved.starts(with: [0xFE, 0xFF]))
        #expect(
            String(data: Data(saved.dropFirst(2)), encoding: .utf16BigEndian)
                == "# After π"
        )
    }

    @MainActor
    @Test func savePreservesExtendedAttributesOnTheEditedFile() async throws {
        let url = temporaryFile(named: "xattr.md")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("# Before".utf8).write(to: url)
        try runXattr(["-w", "com.oneview.test", "keep-me", url.path])

        _ = try await edit("# After", at: url)

        #expect(
            try runXattr(["-p", "com.oneview.test", url.path])
                .trimmingCharacters(in: .whitespacesAndNewlines)
                == "keep-me"
        )
    }

    @MainActor
    @Test func savingThroughSymlinkEditsTargetWithoutReplacingTheLink() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-text-symlink-\(UUID().uuidString)", isDirectory: true)
        let targetURL = directory.appendingPathComponent("target.md")
        let linkURL = directory.appendingPathComponent("link.md")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("# Target".utf8).write(to: targetURL)
        try FileManager.default.createSymbolicLink(
            atPath: linkURL.path,
            withDestinationPath: "target.md"
        )

        _ = try await edit("# Via link", at: linkURL)

        #expect(
            try FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path)
                == "target.md"
        )
        #expect(try String(contentsOf: targetURL, encoding: .utf8) == "# Via link")
    }

    @MainActor
    @Test func finderMetadataAfterOpeningDoesNotBlockSave() async throws {
        let url = temporaryFile(named: "finder-metadata.md")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("# Before".utf8).write(to: url)
        let document = try await loadEditable(url)
        let fingerprint = FileContentFingerprint.make(for: url)
        let modificationDate = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate

        try runXattr(["-w", "com.oneview.finder-test", "opened", url.path])
        #expect(FileContentFingerprint.make(for: url) != fingerprint)
        let currentDate = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        #expect(currentDate == modificationDate)
        document.replaceSource("# After")

        #expect(await document.flush())
        #expect(try String(contentsOf: url, encoding: .utf8) == "# After")
        #expect(try runXattr(["-p", "com.oneview.finder-test", url.path]) == "opened\n")
    }

    @MainActor
    @Test func sameSizeExternalEditWithRestoredTimestampIsNotOverwritten() async throws {
        let url = temporaryFile(named: "external-change.md")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("# Loaded".utf8).write(to: url)
        let document = try await loadEditable(url)
        let modificationDate = try #require(
            url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        )
        try Data("# Editor".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modificationDate], ofItemAtPath: url.path)
        document.replaceSource("# OneView")

        #expect(await !document.flush())
        #expect(document.source == "# OneView")
        #expect(try String(contentsOf: url, encoding: .utf8) == "# Editor")
        #expect(document.saveState == .failed(OneViewL10n.string("error.file_changed_save")))
    }

    @MainActor
    @Test func recoveryCopyLeavesTheOriginalAndExistingDestinationsIntact() async throws {
        let original = temporaryFile(named: "original.md")
        let copy = temporaryFile(named: "copy.md")
        defer {
            try? FileManager.default.removeItem(at: original)
            try? FileManager.default.removeItem(at: copy)
        }
        let encoding = TextDocumentLoader.TextEncoding.utf16LittleEndian(hasBOM: true)
        try encoding.encode("# Before").write(to: original)
        let document = try await loadEditable(original)
        let external = try encoding.encode("# External")
        try external.write(to: original, options: .atomic)
        document.replaceSource("# My edits")
        #expect(await !document.flush())

        await #expect(throws: CocoaError.self) { try await document.saveCopy(to: original) }
        #expect(try await document.saveCopy(to: copy))
        #expect(try Data(contentsOf: original) == external)
        #expect(try Data(contentsOf: copy) == encoding.encode("# My edits"))
        #expect(document.isModified)
        #expect(await document.hasSavedCopyOfCurrentEdits())
        try FileManager.default.removeItem(at: copy)
        #expect(await !document.hasSavedCopyOfCurrentEdits())
        #expect(try await document.saveCopy(to: copy))
        document.replaceSource("# More edits")
        #expect(await !document.hasSavedCopyOfCurrentEdits())
    }

    @MainActor
    @Test func openingThroughTwoPathsDoesNotAllowBothEditsToReplaceTheFile() async throws {
        let directory = temporaryFile(named: "aliases")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appendingPathComponent("target.md")
        let link = directory.appendingPathComponent("link.md")
        try Data("# Before".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let first = try await loadEditable(target)
        let second = try await loadEditable(link)
        first.replaceSource("# First")
        second.replaceSource("# Second")

        async let firstSaved = first.flush()
        async let secondSaved = second.flush()
        let (firstWon, secondWon) = await (firstSaved, secondSaved)
        #expect(firstWon != secondWon)
        #expect(try String(contentsOf: target, encoding: .utf8) == (firstWon ? "# First" : "# Second"))
    }

    @MainActor
    @Test func acceptingARenameDoesNotAdoptUnseenBytes() async throws {
        let original = temporaryFile(named: "before.md")
        let renamed = temporaryFile(named: "renamed.md")
        defer {
            try? FileManager.default.removeItem(at: original)
            try? FileManager.default.removeItem(at: renamed)
        }
        try Data("# Opened".utf8).write(to: original)
        let document = try await loadEditable(original)
        try FileManager.default.moveItem(at: original, to: renamed)
        document.acceptRenamedURL(renamed)
        document.replaceSource("# First edit")
        #expect(await document.flush())

        try Data("# External".utf8).write(to: renamed)
        try FileManager.default.moveItem(at: renamed, to: original)
        document.acceptRenamedURL(original)
        document.replaceSource("# Second edit")
        #expect(await !document.flush())
        #expect(try String(contentsOf: original, encoding: .utf8) == "# External")
    }

    @MainActor
    @Test func consecutiveProductionSavesAdvanceTheExpectedFileSnapshot() async throws {
        let url = temporaryFile(named: "consecutive.md")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("# Before".utf8).write(to: url)
        let loaded = try await TextDocumentLoader.loadDocument(url)
        let document = EditableTextDocument(
            url: url,
            format: loaded.format,
            source: loaded.source,
            fileSnapshot: loaded.fileSnapshot
        )

        document.replaceSource("# First")
        document.save()
        document.replaceSource("# Second")
        document.save()

        #expect(await document.flush())
        #expect(document.saveState == .saved)
        #expect(try String(contentsOf: url, encoding: .utf8) == "# Second")
    }

    @MainActor
    @Test func autosaveWaitsForCompositionAndProtectsAnExternalEdit() async throws {
        let url = temporaryFile(named: "composition.txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("original".utf8).write(to: url)
        let document = try await loadEditable(url)
        #expect(document.replaceSource("変", composing: true))
        try await Task.sleep(for: .milliseconds(900))
        #expect(try String(contentsOf: url, encoding: .utf8) == "original")
        try Data("external".utf8).write(to: url, options: .atomic)
        document.scheduleAutosave()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while case .modified = document.saveState, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        while case .saving = document.saveState, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        guard case .failed = document.saveState else { Issue.record("Expected a save conflict"); return }
        #expect(document.source == "変")
        #expect(try String(contentsOf: url, encoding: .utf8) == "external")
    }

    @MainActor
    private func loadEditable(_ url: URL) async throws -> EditableTextDocument {
        let loaded = try await TextDocumentLoader.loadDocument(url)
        return EditableTextDocument(
            url: url, format: loaded.format, source: loaded.source, fileSnapshot: loaded.fileSnapshot
        )
    }

    @MainActor
    private func edit(_ replacement: String, at url: URL) async throws -> Data {
        let document = try await loadEditable(url)
        document.replaceSource(replacement)
        #expect(await document.flush())
        return try Data(contentsOf: url)
    }

    private func temporaryFile(named name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-text-\(UUID().uuidString)-\(name)")
    }

    @discardableResult
    private func runXattr(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        process.arguments = arguments
        let output = Pipe()
        let error = Pipe()
        process.standardOutput = output
        process.standardError = error
        try process.run()
        process.waitUntilExit()

        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0 else {
            let errorData = error.fileHandleForReading.readDataToEndOfFile()
            let message = String(data: errorData, encoding: .utf8) ?? "xattr failed"
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return String(data: outputData, encoding: .utf8) ?? ""
    }
}
