import Darwin
import Foundation
@testable import OneView
import Testing

@MainActor
struct SVGResourceSchemeHandlerTests {
    @Test func residentSourceAndByteRangesDoNotWaitForFileIO() throws {
        let fixture = try SVGResourceFixture()
        defer { fixture.cleanUp() }
        let original = fixture.svgSource(marker: "resident")
        try original.write(to: fixture.documentURL)
        let source = try SVGPreparedSourceLoader.loadSynchronously(fixture.documentURL)
        let queue = DispatchQueue(label: "oneview.test.blocked-file-io")
        queue.suspend()
        defer { queue.resume() }
        let handler = SVGResourceSchemeHandler(source: source, chunkSize: original.count, queue: queue)
        var request = URLRequest(url: handler.sourceURL)
        let whole = SVGResourceConsumer()
        handler.startLoad(request: request, consumer: whole)
        #expect(whole.finished)
        #expect(whole.data == original)
        request.setValue("bytes=1-4", forHTTPHeaderField: "Range")
        let part = SVGResourceConsumer()
        handler.startLoad(request: request, consumer: part)
        #expect(part.finished)
        #expect((part.response as? HTTPURLResponse)?.statusCode == 206)
        #expect(part.data == original.subdata(in: 1 ..< 5))
    }

    @Test func sourceDocumentAlwaysServesTheExactPreparedBytes() async throws {
        let fixture = try SVGResourceFixture()
        defer { fixture.cleanUp() }
        let original = fixture.svgSource(marker: "prepared")
        try original.write(to: fixture.documentURL)
        let document = try SVGPreparedSourceLoader.loadSynchronously(fixture.documentURL)
        let handler = SVGResourceSchemeHandler(source: document, chunkSize: 7)

        try fixture.svgSource(marker: "changed-on-disk")
            .write(to: fixture.documentURL, options: .atomic)
        let consumer = SVGResourceConsumer()
        handler.startLoad(
            request: URLRequest(url: handler.sourceURL),
            consumer: consumer
        )
        try await consumer.waitUntilCompleted()

        #expect(consumer.finished)
        #expect(consumer.error == nil)
        #expect(consumer.data == original)
        #expect(consumer.response?.mimeType == "image/svg+xml")
        let directoryIsOpen = try withExtendedLifetime(handler) {
            try hasOpenDirectoryDescriptor(for: fixture.directory)
        }
        #expect(!directoryIsOpen)
    }

    @Test func onlyTheSVGBytesOwnTheMainDocumentRoute() async throws {
        let fixture = try SVGResourceFixture()
        defer { fixture.cleanUp() }
        try fixture.svgSource(marker: "direct-document").write(to: fixture.documentURL)
        let handler = try SVGResourceSchemeHandler(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.documentURL)
        )

        #expect(handler.sourceURL.path == "/document.svg")
        let host = try #require(handler.sourceURL.host)
        #expect(handler.isSourceDocumentURL(handler.sourceURL))
        let anchor = try #require(URL(string: "#shape", relativeTo: handler.sourceURL)?.absoluteURL)
        #expect(handler.isSourceDocumentURL(anchor))
        for address in [
            "https://\(host)/document.svg",
            "oneview-svg://another-document/document.svg",
            "oneview-svg://\(host)/other.svg",
            "oneview-svg://user@\(host)/document.svg",
            "oneview-svg://\(host):8080/document.svg",
        ] {
            let foreign = try #require(URL(string: address))
            #expect(!handler.isSourceDocumentURL(foreign))
        }
        for obsoletePath in ["/presentation.html", "/source.svg"] {
            let url = try #require(
                URL(
                    string: "\(SVGResourceSchemeHandler.scheme)://\(host)\(obsoletePath)"
                )
            )
            let consumer = SVGResourceConsumer()
            handler.startLoad(request: URLRequest(url: url), consumer: consumer)
            try await consumer.waitUntilCompleted()

            #expect(!consumer.finished)
            #expect(consumer.data.isEmpty)
            #expect((consumer.error as? URLError)?.code == .noPermissionsToReadFile)
        }
    }

    @Test func relativeResourcesStayInsideTheCurrentDocumentFolder() async throws {
        let fixture = try SVGResourceFixture()
        defer { fixture.cleanUp() }
        let stylesheet = Data("#shape { fill: rgb(10, 20, 30); }".utf8)
        try fixture.svgSource(marker: "prepared").write(to: fixture.documentURL)
        try stylesheet.write(to: fixture.directory.appendingPathComponent("style.css"))
        let handler = try SVGResourceSchemeHandler(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.documentURL)
        )
        let relativeURL = try #require(URL(string: "style.css", relativeTo: handler.sourceURL)?.absoluteURL)
        let consumer = SVGResourceConsumer()

        handler.startLoad(request: URLRequest(url: relativeURL), consumer: consumer)
        try await consumer.waitUntilCompleted()

        #expect(consumer.finished)
        #expect(consumer.error == nil)
        #expect(consumer.data == stylesheet)
        #expect(consumer.response?.mimeType == "text/css")
        let directoryIsOpen = try withExtendedLifetime(handler) {
            try hasOpenDirectoryDescriptor(for: fixture.directory)
        }
        #expect(directoryIsOpen)
    }

    @Test func literalEncodedAndMixedTraversalAreRejectedDeterministically() async throws {
        let fixture = try SVGResourceFixture()
        defer { fixture.cleanUp() }
        try fixture.svgSource(marker: "prepared").write(to: fixture.documentURL)
        let handler = try SVGResourceSchemeHandler(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.documentURL)
        )
        let spellings = [
            "../secret.png",
            "%2e%2e/secret.png",
            ".%2e/secret.png",
            "%2e./secret.png",
            "%252e%252e/secret.png",
        ]

        for spelling in spellings {
            let url = try #require(
                URL(string: spelling, relativeTo: handler.sourceURL)?.absoluteURL
            )
            let consumer = SVGResourceConsumer()
            handler.startLoad(request: URLRequest(url: url), consumer: consumer)
            try await consumer.waitUntilCompleted()

            #expect(!consumer.finished)
            #expect(consumer.data.isEmpty)
            #expect((consumer.error as? URLError)?.code == .noPermissionsToReadFile)
        }
    }

    @Test func openedResourceIdentitySurvivesDeterministicSymlinkSwap() async throws {
        let fixture = try SVGResourceFixture()
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-svg-swap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer {
            fixture.cleanUp()
            try? FileManager.default.removeItem(at: outside)
        }
        try fixture.svgSource(marker: "prepared").write(to: fixture.documentURL)
        let original = Data([0x89, 0x50, 0x4E, 0x47])
        let resource = fixture.directory.appendingPathComponent("pixel.png")
        try original.write(to: resource)
        let outsideFile = outside.appendingPathComponent("outside.png")
        try Data("outside-secret".utf8).write(to: outsideFile)
        let handler = try SVGResourceSchemeHandler(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.documentURL),
            chunkSize: 1
        )
        let resourceURL = try #require(
            URL(string: "pixel.png", relativeTo: handler.sourceURL)?.absoluteURL
        )
        let consumer = SVGResourceConsumer()
        consumer.onResponse = { _ in
            try? FileManager.default.removeItem(at: resource)
            try? FileManager.default.createSymbolicLink(
                at: resource,
                withDestinationURL: outsideFile
            )
        }

        handler.startLoad(request: URLRequest(url: resourceURL), consumer: consumer)
        try await consumer.waitUntilCompleted()

        #expect(consumer.finished)
        #expect(consumer.error == nil)
        #expect(consumer.data == original)
    }

    @Test func symlinksCannotEscapeTheDocumentFolder() async throws {
        let fixture = try SVGResourceFixture()
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-svg-outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer {
            fixture.cleanUp()
            try? FileManager.default.removeItem(at: outside)
        }
        try fixture.svgSource(marker: "prepared").write(to: fixture.documentURL)
        let secret = outside.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: secret)
        let link = fixture.directory.appendingPathComponent("linked.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)
        let handler = try SVGResourceSchemeHandler(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.documentURL)
        )
        let linkedURL = try #require(URL(string: "linked.txt", relativeTo: handler.sourceURL)?.absoluteURL)
        let consumer = SVGResourceConsumer()

        handler.startLoad(request: URLRequest(url: linkedURL), consumer: consumer)
        try await consumer.waitUntilCompleted()

        #expect(!consumer.finished)
        #expect(consumer.data.isEmpty)
        #expect((consumer.error as? URLError)?.code == .noPermissionsToReadFile)
    }

    @Test func arbitrarySiblingSourcesAreNotReadableByTheSVGDocument() async throws {
        let fixture = try SVGResourceFixture()
        defer { fixture.cleanUp() }
        try fixture.svgSource(marker: "prepared").write(to: fixture.documentURL)
        let handler = try SVGResourceSchemeHandler(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.documentURL)
        )

        for name in ["secret.txt", "settings.json", "Source.swift"] {
            try Data("private-\(name)".utf8)
                .write(to: fixture.directory.appendingPathComponent(name))
            let url = try #require(
                URL(string: name, relativeTo: handler.sourceURL)?.absoluteURL
            )
            let consumer = SVGResourceConsumer()
            handler.startLoad(request: URLRequest(url: url), consumer: consumer)
            try await consumer.waitUntilCompleted()

            #expect(!consumer.finished)
            #expect(consumer.data.isEmpty)
            #expect((consumer.error as? URLError)?.code == .noPermissionsToReadFile)
        }
    }

    @Test func resourcesInsideSiblingPackagesAreNotReadable() async throws {
        let fixture = try SVGResourceFixture()
        defer { fixture.cleanUp() }
        try fixture.svgSource(marker: "prepared").write(to: fixture.documentURL)
        let packageResources = fixture.directory
            .appendingPathComponent("Sibling.app/Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(
            at: packageResources,
            withIntermediateDirectories: true
        )
        try Data("private-package-image".utf8)
            .write(to: packageResources.appendingPathComponent("secret.png"))
        let handler = try SVGResourceSchemeHandler(
            source: SVGPreparedSourceLoader.loadSynchronously(fixture.documentURL)
        )
        let url = try #require(
            URL(
                string: "Sibling.app/Contents/Resources/secret.png",
                relativeTo: handler.sourceURL
            )?.absoluteURL
        )
        let consumer = SVGResourceConsumer()

        handler.startLoad(request: URLRequest(url: url), consumer: consumer)
        try await consumer.waitUntilCompleted()

        #expect(!consumer.finished)
        #expect(consumer.data.isEmpty)
        #expect((consumer.error as? URLError)?.code == .noPermissionsToReadFile)
    }
}

/// Observe the actual process descriptors for this test's unique directory.
private func hasOpenDirectoryDescriptor(for url: URL) throws -> Bool {
    var directory = stat()
    guard url.withUnsafeFileSystemRepresentation({ Darwin.lstat($0, &directory) }) == 0 else {
        throw CocoaError(.fileReadUnknown)
    }
    let descriptors = try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").compactMap(Int32.init)
    return descriptors.contains { descriptor in
        var entry = stat()
        return fstat(descriptor, &entry) == 0
            && entry.st_dev == directory.st_dev && entry.st_ino == directory.st_ino
    }
}

private struct SVGResourceFixture {
    let directory: URL
    let documentURL: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-svg-resource-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        documentURL = directory.appendingPathComponent("document.svg")
    }

    func svgSource(marker: String) -> Data {
        Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="120" height="80">
              <rect id="\(marker)" width="120" height="80"/>
            </svg>
            """.utf8
        )
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

final class SVGResourceConsumer: URLSchemeLoadConsumer, @unchecked Sendable {
    var onResponse: ((URLResponse) -> Void)?

    private let lock = NSLock()
    private var storedResponse: URLResponse?
    private var storedData = Data()
    private var storedFinished = false
    private var storedError: Error?

    var response: URLResponse? {
        lock.withLock { storedResponse }
    }

    var data: Data {
        lock.withLock { storedData }
    }

    var finished: Bool {
        lock.withLock { storedFinished }
    }

    var error: Error? {
        lock.withLock { storedError }
    }

    func didReceive(_ response: URLResponse) {
        lock.withLock { storedResponse = response }
        onResponse?(response)
    }

    func didReceive(_ data: Data) {
        lock.withLock { storedData.append(data) }
    }

    func didFinish() {
        lock.withLock { storedFinished = true }
    }

    func didFailWithError(_ error: Error) {
        lock.withLock { storedError = error }
    }

    func waitUntilCompleted() async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while !finished, error == nil, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        if !finished, error == nil {
            Issue.record("Timed out waiting for SVG resource")
        }
    }
}
