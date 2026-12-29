import Foundation
@testable import OneView
import Testing

struct SourceAliasTests {
    @Test func textAliasKeepsItsOwnFormatAndDoesNotConsumeTheOriginal() async throws {
        let aliases = try SourceAliases(original: "a.md", link: "b.txt", source: "# heading")
        defer { aliases.remove() }
        let repository = PresentationSourceRepository.isolated()
        #expect(FileContentFingerprint.make(for: aliases.original) == FileContentFingerprint.make(for: aliases.link))
        let outcome = await repository.prefetch(ImageAsset(url: aliases.original), plan: .text(.markdown))
        #expect(outcome == .admitted)
        let linked = try await repository.takeText(aliases.link, format: .source(.plain))
        #expect(linked.format == .source(.plain))
        #expect(await repository.cache.count == 1)
        let original = try await repository.takeText(aliases.original, format: .markdown)
        #expect(original.format == .markdown)
        #expect(original.source == linked.source)
        #expect(await repository.cache.isEmpty)
    }

    @Test func simultaneousAliasLoadsKeepSeparatePreparationContexts() async throws {
        let aliases = try SourceAliases(original: "simultaneous.md", link: "other.txt", source: "# example")
        defer { aliases.remove() }
        let loader = AliasLoadGate()
        let repository = PresentationSourceRepository(textDocumentLoader: loader.load)
        let original = Task { try await repository.takeText(aliases.original, format: .markdown) }
        let alias = Task { try await repository.takeText(aliases.link, format: .source(.plain)) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await loader.urls.count < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await loader.urls == [aliases.original, aliases.link])
        #expect(await repository.flights.count == 2)
        await loader.release()
        let documents = try await (original.value, alias.value)
        #expect(documents.0.format == .markdown)
        #expect(documents.1.format == .source(.plain))
        #expect(await repository.flights.isEmpty)
    }

    @Test func svgAliasResolvesTheImageUnderTheRequestedDirectory() async throws {
        let aliases = try SourceAliases(
            original: "one.svg", link: "two.svg",
            source: """
            <svg xmlns="http://www.w3.org/2000/svg" width="20" height="20"><image href="picture.png"/></svg>
            """
        )
        defer { aliases.remove() }
        let first = aliases.original.deletingLastPathComponent().appendingPathComponent("picture.png")
        let second = aliases.link.deletingLastPathComponent().appendingPathComponent("picture.png")
        try Data([1]).write(to: first)
        try Data([2]).write(to: second)
        let repository = PresentationSourceRepository.isolated()
        #expect(await repository.prefetch(ImageAsset(url: aliases.original), plan: .svg) == .admitted)
        let linked = try await repository.takeSVG(aliases.link)
        let cold = try await repository.takeSVG(aliases.link)
        let original = try await repository.takeSVG(aliases.original)
        #expect(linked.sourceURL == aliases.link)
        #expect(linked.resourceRoot == cold.resourceRoot)
        #expect(linked.resourceRoot != original.resourceRoot)
        let root = try #require(linked.resourceRoot)
        let resource = try root.authorizeAndOpen(fileURL: second, policy: .svg)
        guard case let .file(handle) = resource.storage else {
            Issue.record("Expected an opened image resource")
            return
        }
        defer { try? handle.close() }
        #expect(try handle.readToEnd() == Data([2]))
        #expect(throws: URLError.self) { try root.authorizeAndOpen(fileURL: first, policy: .svg) }
    }
}

private actor AliasLoadGate {
    private(set) var urls: Set<URL> = []
    private var released = false
    private var continuations: [CheckedContinuation<Void, Never>] = []

    func load(_ url: URL) async throws -> TextDocumentLoader.LoadedDocument {
        urls.insert(url)
        if !released {
            await withCheckedContinuation { continuations.append($0) }
        }
        return try await TextDocumentLoader.loadDocument(url)
    }

    func release() {
        released = true
        continuations.forEach { $0.resume() }
        continuations.removeAll()
    }
}

private struct SourceAliases {
    let directory: URL
    let original: URL
    let link: URL

    init(original: String, link: String, source: String) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true).standardizedFileURL
        self.original = directory.appendingPathComponent("source/\(original)")
        self.link = directory.appendingPathComponent("alias/\(link)")
        for url in [self.original, self.link] {
            let folder = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data(source.utf8).write(to: self.original)
        try FileManager.default.createSymbolicLink(at: self.link, withDestinationURL: self.original)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}
