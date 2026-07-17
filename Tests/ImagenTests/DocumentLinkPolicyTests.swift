import Foundation
@testable import Imagen
import Testing

struct DocumentLinkPolicyTests {
    @Test func opensWebMailAndLocalDocumentMediaLinks() throws {
        let fixture = try DocumentLinkPolicyFixture()
        let markdown = try fixture.write("chapter.md", contents: "# Chapter")
        let image = try fixture.write("photo.png", contents: "not really a png")

        #expect(try DocumentLinkPolicy.canOpen(
            #require(URL(string: "https://example.com")),
            documentRoot: fixture.root
        ))
        #expect(try DocumentLinkPolicy.canOpen(
            #require(URL(string: "http://example.com")),
            documentRoot: fixture.root
        ))
        #expect(try DocumentLinkPolicy.canOpen(
            #require(URL(string: "mailto:hello@example.com")),
            documentRoot: fixture.root
        ))
        #expect(DocumentLinkPolicy.canOpen(markdown, documentRoot: fixture.root))
        #expect(DocumentLinkPolicy.canOpen(image, documentRoot: fixture.root))
    }

    @Test func opensFilesInDocumentSubdirectories() throws {
        let fixture = try DocumentLinkPolicyFixture()
        let nested = try fixture.write("notes/diagram.mmd", contents: "graph TD; A-->B")

        #expect(DocumentLinkPolicy.canOpen(nested, documentRoot: fixture.root))
    }

    @Test func blocksEscapingAndSymlinkEscapingFileLinks() throws {
        let fixture = try DocumentLinkPolicyFixture()
        let outside = try fixture.writeOutside("outside.md", contents: "# Outside")
        let symlink = fixture.root.appendingPathComponent("linked.md")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: outside)

        #expect(!DocumentLinkPolicy.canOpen(outside, documentRoot: fixture.root))
        #expect(!DocumentLinkPolicy.canOpen(symlink, documentRoot: fixture.root))
    }

    @Test func blocksPackagesUnacceptedExecutablesDirectoriesAndMissingFiles() throws {
        let fixture = try DocumentLinkPolicyFixture()
        let app = fixture.root.appendingPathComponent("Tool.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let command = try fixture.write("run.command", contents: "#!/bin/sh\necho nope\n")
        let executable = try fixture.write("launch.txt", contents: "executable text")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let directory = fixture.root.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let missing = fixture.root.appendingPathComponent("missing.md")

        #expect(!DocumentLinkPolicy.canOpen(app, documentRoot: fixture.root))
        #expect(!DocumentLinkPolicy.canOpen(command, documentRoot: fixture.root))
        #expect(!DocumentLinkPolicy.canOpen(executable, documentRoot: fixture.root))
        #expect(!DocumentLinkPolicy.canOpen(directory, documentRoot: fixture.root))
        #expect(!DocumentLinkPolicy.canOpen(missing, documentRoot: fixture.root))
    }

    @Test func blocksUnsupportedSchemesAndFileLinksWithoutDocumentRoot() throws {
        let fixture = try DocumentLinkPolicyFixture()
        let markdown = try fixture.write("chapter.md", contents: "# Chapter")

        #expect(try !DocumentLinkPolicy.canOpen(
            #require(URL(string: "data:text/html,payload")),
            documentRoot: fixture.root
        ))
        #expect(try !DocumentLinkPolicy.canOpen(
            #require(URL(string: "custom-app://payload")),
            documentRoot: fixture.root
        ))
        #expect(!DocumentLinkPolicy.canOpen(markdown, documentRoot: nil))
    }
}

private final class DocumentLinkPolicyFixture {
    private let base: URL
    let root: URL
    private let outsideRoot: URL

    init() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-link-policy-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("document", isDirectory: true)
        outsideRoot = base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: base)
    }

    func write(_ relativePath: String, contents: String) throws -> URL {
        try write(relativePath, contents: contents, inside: root)
    }

    func writeOutside(_ relativePath: String, contents: String) throws -> URL {
        try write(relativePath, contents: contents, inside: outsideRoot)
    }

    private func write(_ relativePath: String, contents: String, inside directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try contents.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        return url
    }
}
