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
    @Test func externallyChangedDocumentIsNotOverwritten() async throws {
        let url = temporaryFile(named: "external-change.md")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("# Loaded".utf8).write(to: url)
        let loaded = try await TextDocumentLoader.loadDocument(url)
        let document = EditableTextDocument(
            url: url,
            format: loaded.format,
            source: loaded.source,
            fileSnapshot: loaded.fileSnapshot
        )

        try Data("# External".utf8).write(to: url, options: .atomic)
        document.replaceSource("# OneView")
        document.save()
        try await waitUntil {
            if case .failed = document.saveState { return true }
            return false
        }

        #expect(try String(contentsOf: url, encoding: .utf8) == "# External")
        if case let .failed(message) = document.saveState {
            #expect(message == "Файл изменён другой программой; сохранение отменено")
        } else {
            Issue.record("Expected an external-change conflict")
        }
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
    private func edit(_ replacement: String, at url: URL) async throws -> Data {
        let loaded = try await TextDocumentLoader.loadDocument(url)
        let document = EditableTextDocument(
            url: url,
            format: loaded.format,
            source: loaded.source,
            fileSnapshot: loaded.fileSnapshot
        )
        document.replaceSource(replacement)
        document.save()
        try await waitUntil { document.saveState == .saved }
        return try Data(contentsOf: url)
    }

    private func temporaryFile(named name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-text-\(UUID().uuidString)-\(name)")
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(1),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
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
