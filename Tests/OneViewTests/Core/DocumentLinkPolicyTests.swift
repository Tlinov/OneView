import Foundation
@testable import OneView
import Testing

struct DocumentLinkPolicyTests {
    @Test func routesWebMailAndLocalDocumentMediaLinks() throws {
        let fixture = try DocumentLinkPolicyFixture()
        let markdown = try fixture.write("chapter.md", contents: "# Chapter")
        let image = try fixture.write("photo.png", contents: "not really a png")
        let https = try #require(URL(string: "https://example.com"))
        let http = try #require(URL(string: "http://example.com"))
        let mail = try #require(URL(string: "mailto:hello@example.com"))

        #expect(DocumentLinkPolicy.action(for: https, documentRoot: fixture.root) == .openExternal(https))
        #expect(DocumentLinkPolicy.action(for: http, documentRoot: fixture.root) == .openExternal(http))
        #expect(DocumentLinkPolicy.action(for: mail, documentRoot: fixture.root) == .openExternal(mail))
        #expect(DocumentLinkPolicy.action(for: markdown, documentRoot: fixture.root) == .revealInFinder(markdown))
        #expect(DocumentLinkPolicy.action(for: image, documentRoot: fixture.root) == .revealInFinder(image))
    }

    @Test func opensFilesInDocumentSubdirectories() throws {
        let fixture = try DocumentLinkPolicyFixture()
        let nested = try fixture.write("notes/diagram.mmd", contents: "graph TD; A-->B")

        #expect(DocumentLinkPolicy.action(for: nested, documentRoot: fixture.root) == .revealInFinder(nested))
    }

    @Test func blocksEscapingAndSymlinkEscapingFileLinks() throws {
        let fixture = try DocumentLinkPolicyFixture()
        let outside = try fixture.writeOutside("outside.md", contents: "# Outside")
        let symlink = fixture.root.appendingPathComponent("linked.md")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: outside)

        #expect(DocumentLinkPolicy.action(for: outside, documentRoot: fixture.root) == nil)
        #expect(DocumentLinkPolicy.action(for: symlink, documentRoot: fixture.root) == nil)
    }

    @Test func wikiLinksUseSiblingFirstAndReturnAllNestedMatches() async throws {
        let fixture = try DocumentLinkPolicyFixture()
        let origin = try fixture.write("Plan.md", contents: "")
        let first = try fixture.write("a/Итоги.md", contents: "")
        let second = try fixture.write("b/Итоги.md", contents: "")
        let link = TextDocumentLink(kind: .wiki, value: "Итоги#Общее")
        let nested = await link.destinations(from: origin)
        #expect(nested.map(\.url) == [first, second])
        #expect(nested.allSatisfy { $0.heading == "Общее" })
        let sibling = try fixture.write("Итоги.md", contents: "")
        #expect(await link.destinations(from: origin).map(\.url) == [sibling])
        let direct = TextDocumentLink(kind: .document, value: "a/Итоги.md#Общее")
        #expect(await direct.destinations(from: origin).map(\.url) == [first])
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

        #expect(DocumentLinkPolicy.action(for: app, documentRoot: fixture.root) == nil)
        #expect(DocumentLinkPolicy.action(for: command, documentRoot: fixture.root) == nil)
        #expect(DocumentLinkPolicy.action(for: executable, documentRoot: fixture.root) == nil)
        #expect(DocumentLinkPolicy.action(for: directory, documentRoot: fixture.root) == nil)
        #expect(DocumentLinkPolicy.action(for: missing, documentRoot: fixture.root) == nil)
    }

    @Test func blocksUnsupportedSchemesAndFileLinksWithoutDocumentRoot() throws {
        let fixture = try DocumentLinkPolicyFixture()
        let markdown = try fixture.write("chapter.md", contents: "# Chapter")
        let data = try #require(URL(string: "data:text/html,payload"))
        let custom = try #require(URL(string: "custom-app://payload"))

        #expect(DocumentLinkPolicy.action(for: data, documentRoot: fixture.root) == nil)
        #expect(DocumentLinkPolicy.action(for: custom, documentRoot: fixture.root) == nil)
        #expect(DocumentLinkPolicy.action(for: markdown, documentRoot: nil) == nil)
    }

    @Test func resolvesRenderedPathsForFinderWithoutWeakeningFileLinkPolicy() throws {
        let fixture = try DocumentLinkPolicyFixture()
        let relative = try fixture.write("notes/chapter.md", contents: "# Chapter")
        let outside = try fixture.writeOutside("outside.txt", contents: "Outside")

        #expect(DocumentLinkPolicy.action(
            forPath: "notes/chapter.md",
            relativeTo: fixture.root
        ) == .revealInFinder(relative))
        #expect(DocumentLinkPolicy.action(
            forPath: outside.path,
            relativeTo: fixture.root
        ) == .revealInFinder(outside))
        #expect(DocumentLinkPolicy.action(
            forPath: "missing.txt",
            relativeTo: fixture.root
        ) == nil)
    }
}

private final class DocumentLinkPolicyFixture {
    private let base: URL
    let root: URL
    private let outsideRoot: URL

    init() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-link-policy-\(UUID().uuidString)", isDirectory: true)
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
