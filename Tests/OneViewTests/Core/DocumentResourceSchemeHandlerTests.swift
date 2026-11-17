import Foundation
@testable import OneView
import Testing

@MainActor
struct DocumentResourceSchemeHandlerTests {
    @Test("Streams local media with content type and byte ranges")
    func streamsRangeWithoutReadingWholeFile() async throws {
        let fixture = try ResourceFixture(fileName: "clip.mp4", bytes: Array(0 ..< 128))
        defer { fixture.cleanUp() }
        let handler = DocumentResourceSchemeHandler(chunkSize: 7)
        let consumer = MockResourceConsumer()
        try handler.startLoad(
            request: fixture.request(handler: handler, range: "bytes=10-19"),
            consumer: consumer
        )
        try await consumer.waitUntilFinished()

        let response = try #require(consumer.responses.first as? HTTPURLResponse)
        #expect(response.statusCode == 206)
        #expect(response.value(forHTTPHeaderField: "Content-Range") == "bytes 10-19/128")
        #expect(response.value(forHTTPHeaderField: "Accept-Ranges") == "bytes")
        #expect(response.value(forHTTPHeaderField: "X-Content-Type-Options") == "nosniff")
        #expect(response.mimeType == "video/mp4")
        #expect(consumer.receivedData == Data(10 ... 19))
        #expect(consumer.error == nil)
    }

    @Test("Rejects file URLs outside the registered Markdown folder")
    func rejectsEscapingResource() async throws {
        let root = try TemporaryDirectory(prefix: "oneview-resource-root")
        let outside = try TemporaryDirectory(prefix: "oneview-resource-outside")
        defer {
            root.cleanUp()
            outside.cleanUp()
        }
        let handler = DocumentResourceSchemeHandler()
        let base = try handler.register(documentID: "doc", root: EmbeddedDocumentResourceRoot(root.url))
        let externalURL = outside.url.appendingPathComponent("outside.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: externalURL)
        let consumer = MockResourceConsumer()

        try handler.startLoad(
            request: URLRequest(url: resourceURL(base: base, file: externalURL)),
            consumer: consumer
        )
        try await consumer.waitUntilCompleted()

        #expect(consumer.receivedData.isEmpty)
        #expect(consumer.finished == false)
        #expect((consumer.error as? URLError)?.code == .noPermissionsToReadFile)
    }

    @Test("Rejects literal, encoded, and mixed traversal before filesystem access")
    func rejectsEveryTraversalSpelling() async throws {
        let root = try TemporaryDirectory(prefix: "oneview-resource-traversal")
        defer { root.cleanUp() }
        let handler = DocumentResourceSchemeHandler()
        let base = try handler.register(documentID: "doc", root: EmbeddedDocumentResourceRoot(root.url))
        let rootPath = root.url.path
        let targetSpellings = [
            "\(rootPath)/../secret.png",
            "\(rootPath)/%2e%2e/secret.png",
            "\(rootPath)/.%2e/secret.png",
            "\(rootPath)/%2e./secret.png",
            "\(rootPath)/%252e%252e/secret.png",
        ]

        for spelling in targetSpellings {
            let target = try #require(URL(string: "file://\(spelling)"))
            let consumer = MockResourceConsumer()
            try handler.startLoad(
                request: URLRequest(url: resourceURL(base: base, file: target)),
                consumer: consumer
            )
            try await consumer.waitUntilCompleted()

            #expect(consumer.receivedData.isEmpty)
            #expect(!consumer.finished)
            #expect((consumer.error as? URLError)?.code == .noPermissionsToReadFile)
        }
    }

    @Test("Streams the authorized descriptor when the path is swapped to a symlink")
    func streamsAuthorizedDescriptorAcrossSymlinkSwap() async throws {
        let fixture = try ResourceFixture(
            fileName: "pixel.png",
            bytes: [0x89, 0x50, 0x4E, 0x47]
        )
        let outside = try TemporaryDirectory(prefix: "oneview-resource-swap-outside")
        defer {
            fixture.cleanUp()
            outside.cleanUp()
        }
        let outsideFile = outside.url.appendingPathComponent("outside.png")
        try Data("outside-secret".utf8).write(to: outsideFile)
        let handler = DocumentResourceSchemeHandler(chunkSize: 1)
        let consumer = MockResourceConsumer()
        consumer.onResponse = { _ in
            try? FileManager.default.removeItem(at: fixture.fileURL)
            try? FileManager.default.createSymbolicLink(
                at: fixture.fileURL,
                withDestinationURL: outsideFile
            )
        }

        try handler.startLoad(request: fixture.request(handler: handler), consumer: consumer)
        try await consumer.waitUntilFinished()

        #expect(consumer.receivedData == Data([0x89, 0x50, 0x4E, 0x47]))
        #expect(consumer.error == nil)
    }

    @Test("Registered root descriptor survives replacement of its directory path")
    func registeredRootDescriptorSurvivesDirectoryReplacement() async throws {
        let parent = try TemporaryDirectory(prefix: "oneview-resource-root-swap")
        defer { parent.cleanUp() }
        let root = parent.url.appendingPathComponent("document", isDirectory: true)
        let movedRoot = parent.url.appendingPathComponent("original", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let requestedFile = root.appendingPathComponent("pixel.png")
        let original = Data([0x89, 0x50, 0x4E, 0x47])
        try original.write(to: requestedFile)
        let handler = DocumentResourceSchemeHandler(chunkSize: 1)
        let base = try handler.register(documentID: "doc", root: EmbeddedDocumentResourceRoot(root))

        try FileManager.default.moveItem(at: root, to: movedRoot)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try Data("replacement-secret".utf8).write(to: requestedFile)
        let consumer = MockResourceConsumer()
        try handler.startLoad(
            request: URLRequest(url: resourceURL(base: base, file: requestedFile)),
            consumer: consumer
        )
        try await consumer.waitUntilFinished()

        #expect(consumer.receivedData == original)
        #expect(consumer.error == nil)
    }

    @Test("Rejects symlinks and executable regular files inside the registered root")
    func rejectsSymlinksAndExecutables() async throws {
        let fixture = try ResourceFixture(fileName: "pixel.png", bytes: [1, 2, 3, 4])
        let outside = try TemporaryDirectory(prefix: "oneview-resource-link-outside")
        defer {
            fixture.cleanUp()
            outside.cleanUp()
        }
        let handler = DocumentResourceSchemeHandler()
        let base = try handler.register(documentID: "doc", root: EmbeddedDocumentResourceRoot(fixture.directory.url))
        let outsideFile = outside.url.appendingPathComponent("outside.png")
        try Data("outside-secret".utf8).write(to: outsideFile)
        let link = fixture.directory.url.appendingPathComponent("linked.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outsideFile)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fixture.fileURL.path
        )

        for target in [link, fixture.fileURL] {
            let consumer = MockResourceConsumer()
            try handler.startLoad(
                request: URLRequest(url: resourceURL(base: base, file: target)),
                consumer: consumer
            )
            try await consumer.waitUntilCompleted()

            #expect(consumer.receivedData.isEmpty)
            #expect(!consumer.finished)
            #expect((consumer.error as? URLError)?.code == .noPermissionsToReadFile)
        }
    }

    @Test("Stop cancels active streaming without finishing the scheme task")
    func stopCancelsActiveStream() async throws {
        let fixture = try ResourceFixture(fileName: "movie.mp4", bytes: Array(repeating: 42, count: 1024))
        defer { fixture.cleanUp() }
        let handler = DocumentResourceSchemeHandler(chunkSize: 1)
        let consumer = MockResourceConsumer()
        let load = try handler.startLoad(
            request: fixture.request(handler: handler),
            consumer: consumer
        )
        consumer.onData = { _, count in
            if count == 1 { load.cancel() }
        }

        try await consumer.waitForDataCount(1)
        try await Task.sleep(for: .milliseconds(80))

        #expect(consumer.receivedData.count == 1)
        #expect(consumer.finished == false)
        #expect(consumer.error == nil)
    }

    @Test("Allows registered PDF as a streamed document resource")
    func allowsPDFResource() async throws {
        let fixture = try ResourceFixture(fileName: "document.pdf", bytes: [0x25, 0x50, 0x44, 0x46])
        defer { fixture.cleanUp() }
        let handler = DocumentResourceSchemeHandler(chunkSize: 2)
        let consumer = MockResourceConsumer()

        try handler.startLoad(request: fixture.request(handler: handler), consumer: consumer)
        try await consumer.waitUntilFinished()

        #expect(consumer.responses.first?.mimeType == "application/pdf")
        #expect(consumer.receivedData == Data([0x25, 0x50, 0x44, 0x46]))
        #expect(consumer.finished)
    }

    @Test("Rejects non-media files inside the registered Markdown folder")
    func rejectsLocalTextResource() async throws {
        let fixture = try ResourceFixture(fileName: "secret.txt", bytes: Array("private".utf8))
        defer { fixture.cleanUp() }
        let handler = DocumentResourceSchemeHandler()
        let consumer = MockResourceConsumer()

        try handler.startLoad(request: fixture.request(handler: handler), consumer: consumer)
        try await consumer.waitUntilCompleted()

        #expect(consumer.receivedData.isEmpty)
        #expect(consumer.finished == false)
        #expect((consumer.error as? URLError)?.code == .noPermissionsToReadFile)
    }

    @Test("A long media stream does not serialize independent document resources")
    func streamsIndependentResourcesConcurrently() async throws {
        let fixture = try ResourceFixture(
            fileName: "large.mp4",
            bytes: Array(repeating: 42, count: 1024)
        )
        defer { fixture.cleanUp() }
        let secondURL = fixture.directory.url.appendingPathComponent("poster.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: secondURL)
        let handler = DocumentResourceSchemeHandler(chunkSize: 1)
        let blockingConsumer = BlockingResourceConsumer()
        defer { blockingConsumer.release() }

        try handler.startLoad(
            request: fixture.request(handler: handler),
            consumer: blockingConsumer
        )
        try await blockingConsumer.waitUntilBlocked()

        let secondConsumer = MockResourceConsumer()
        let base = try handler.register(documentID: "doc", root: EmbeddedDocumentResourceRoot(fixture.directory.url))
        try handler.startLoad(
            request: URLRequest(url: resourceURL(base: base, file: secondURL)),
            consumer: secondConsumer
        )
        try await secondConsumer.waitUntilFinished()

        #expect(secondConsumer.receivedData == Data([0x89, 0x50, 0x4E, 0x47]))
    }

    @Test("A renderer releases only its exact document roots")
    func removesExactRootsByDocumentLifecycle() async throws {
        let fixture = try ResourceFixture(fileName: "pixel.png", bytes: [0x89, 0x50, 0x4E, 0x47])
        defer { fixture.cleanUp() }
        let handler = DocumentResourceSchemeHandler()
        let bases = try (0 ..< 5).map { index in
            try handler.register(documentID: "doc-\(index)", root: EmbeddedDocumentResourceRoot(fixture.directory.url))
        }

        let retainedConsumer = MockResourceConsumer()
        try handler.startLoad(
            request: URLRequest(url: resourceURL(base: bases[0], file: fixture.fileURL)),
            consumer: retainedConsumer
        )
        try await retainedConsumer.waitUntilFinished()
        #expect(retainedConsumer.receivedData == Data([0x89, 0x50, 0x4E, 0x47]))

        handler.remove(documentIDs: Set((0 ..< 4).map { "doc-\($0)" }))
        let releasedConsumer = MockResourceConsumer()
        try handler.startLoad(
            request: URLRequest(url: resourceURL(base: bases[0], file: fixture.fileURL)),
            consumer: releasedConsumer
        )
        try await releasedConsumer.waitUntilCompleted()
        #expect((releasedConsumer.error as? URLError)?.code == .badURL)

        let survivingConsumer = MockResourceConsumer()
        try handler.startLoad(
            request: URLRequest(url: resourceURL(base: bases[4], file: fixture.fileURL)),
            consumer: survivingConsumer
        )
        try await survivingConsumer.waitUntilFinished()
        #expect(survivingConsumer.receivedData == Data([0x89, 0x50, 0x4E, 0x47]))
    }
}

private final class BlockingResourceConsumer: URLSchemeLoadConsumer, @unchecked Sendable {
    private let releaseGate = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var storedIsBlocked = false

    private var isBlocked: Bool {
        lock.withLock { storedIsBlocked }
    }

    func didReceive(_: URLResponse) {}

    func didReceive(_: Data) {
        let shouldBlock = lock.withLock { () -> Bool in
            guard !storedIsBlocked else { return false }
            storedIsBlocked = true
            return true
        }
        guard shouldBlock else { return }
        releaseGate.wait()
    }

    func didFinish() {}
    func didFailWithError(_: Error) {}

    func release() {
        releaseGate.signal()
    }

    @MainActor
    func waitUntilBlocked() async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while !isBlocked, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(isBlocked)
    }
}

private final class MockResourceConsumer: URLSchemeLoadConsumer, @unchecked Sendable {
    var onData: ((Data, Int) -> Void)?
    var onResponse: ((URLResponse) -> Void)?

    private let stateQueue = DispatchQueue(label: "oneview.mock-url-scheme-task")
    private var storedResponses: [URLResponse] = []
    private var storedData = Data()
    private var storedFinished = false
    private var storedError: Error?

    var responses: [URLResponse] {
        stateQueue.sync { storedResponses }
    }

    var receivedData: Data {
        stateQueue.sync { storedData }
    }

    var finished: Bool {
        stateQueue.sync { storedFinished }
    }

    var error: Error? {
        stateQueue.sync { storedError }
    }

    func didReceive(_ response: URLResponse) {
        stateQueue.sync { storedResponses.append(response) }
        onResponse?(response)
    }

    func didReceive(_ data: Data) {
        let count = stateQueue.sync { () -> Int in
            storedData.append(data)
            return storedData.count
        }
        onData?(data, count)
    }

    func didFinish() {
        stateQueue.sync { storedFinished = true }
    }

    func didFailWithError(_ error: Error) {
        stateQueue.sync { storedError = error }
    }

    @MainActor
    func waitUntilFinished() async throws {
        try await waitUntil { self.finished }
    }

    @MainActor
    func waitUntilCompleted() async throws {
        try await waitUntil { self.finished || self.error != nil }
    }

    @MainActor
    func waitForDataCount(_ count: Int) async throws {
        try await waitUntil { self.receivedData.count >= count }
    }

    @MainActor
    private func waitUntil(_ predicate: @escaping () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while clock.now < deadline {
            let done = predicate()
            if done { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for URL scheme task")
    }
}

private struct ResourceFixture {
    let directory: TemporaryDirectory
    let fileURL: URL

    init(fileName: String, bytes: [UInt8]) throws {
        directory = try TemporaryDirectory(prefix: "oneview-resource-fixture")
        fileURL = directory.url.appendingPathComponent(fileName)
        try Data(bytes).write(to: fileURL)
    }

    @MainActor
    func request(handler: DocumentResourceSchemeHandler, range: String? = nil) throws -> URLRequest {
        let base = try handler.register(documentID: "doc", root: EmbeddedDocumentResourceRoot(directory.url))
        var request = try URLRequest(url: resourceURL(base: base, file: fileURL))
        if let range { request.setValue(range, forHTTPHeaderField: "Range") }
        return request
    }

    func cleanUp() {
        directory.cleanUp()
    }
}

private struct TemporaryDirectory {
    let url: URL

    init(prefix: String) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: url)
    }
}

private func resourceURL(base: URL, file: URL) throws -> URL {
    var components = try #require(URLComponents(url: base, resolvingAgainstBaseURL: false))
    components.queryItems = [URLQueryItem(name: "url", value: file.absoluteString)]
    return try #require(components.url)
}
