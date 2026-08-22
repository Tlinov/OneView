import Foundation
@testable import OneView
import Testing

struct DocumentRendererAssetSchemeHandlerTests {
    @Test("Packaged resources win without touching the SwiftPM fallback")
    func packagedResourceLookupIsLazy() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-renderer-resource-\(UUID().uuidString)", isDirectory: true)
        let rendererRoot = root.appendingPathComponent("DocumentRenderer", isDirectory: true)
        try FileManager.default.createDirectory(at: rendererRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundled = rendererRoot.appendingPathComponent("runtime.js")
        try Data("runtime".utf8).write(to: bundled)
        var packageLookups = 0

        let resolved = try DocumentRendererResource.url(
            named: "runtime.js",
            bundledResourceRoot: root
        ) {
            packageLookups += 1
            return URL(fileURLWithPath: "/should-not-be-used")
        }

        #expect(resolved == bundled)
        #expect(packageLookups == 0)
    }

    @MainActor
    @Test func readsLazyAssetsAwayFromTheWebKitMainThread() {
        let loader = RendererAssetLoaderProbe(data: Data("renderer".utf8))
        let consumer = RendererAssetConsumer()
        let handler = DocumentRendererAssetSchemeHandler(dataLoader: loader.load)

        _ = handler.startLoad(request: Self.assetRequest, consumer: consumer)

        #expect(consumer.waitUntilCompleted())
        #expect(loader.waitUntilCompleted())
        #expect(loader.didRunOnMainThread == false)
        #expect(consumer.receivedData == Data("renderer".utf8))
        #expect(consumer.failure == nil)
    }

    @MainActor
    @Test func cancellationSuppressesDeliveryAfterAnInFlightRead() {
        let loader = BlockingRendererAssetLoader()
        let consumer = RendererAssetConsumer()
        let handler = DocumentRendererAssetSchemeHandler(dataLoader: loader.load)
        let load = handler.startLoad(request: Self.assetRequest, consumer: consumer)
        #expect(loader.waitUntilStarted())

        load.cancel()
        loader.release()

        #expect(loader.waitUntilCompleted())
        #expect(!consumer.waitUntilCompleted(timeout: 0.1))
        #expect(consumer.receivedData == nil)
        #expect(consumer.failure == nil)
    }

    private static var assetRequest: URLRequest {
        URLRequest(url: URL(string: "oneview-renderer://assets/text-document-runtime.min.js")!)
    }
}

private final class RendererAssetLoaderProbe: @unchecked Sendable {
    private let data: Data
    private let lock = NSLock()
    private let completed = DispatchSemaphore(value: 0)
    private var ranOnMainThread: Bool?

    init(data: Data) {
        self.data = data
    }

    var didRunOnMainThread: Bool? {
        lock.withLock { ranOnMainThread }
    }

    func load(_: URL) throws -> Data {
        lock.withLock { ranOnMainThread = Thread.isMainThread }
        completed.signal()
        return data
    }

    func waitUntilCompleted() -> Bool {
        completed.wait(timeout: .now() + 1) == .success
    }
}

private final class BlockingRendererAssetLoader: @unchecked Sendable {
    private let started = DispatchSemaphore(value: 0)
    private let releaseSignal = DispatchSemaphore(value: 0)
    private let completed = DispatchSemaphore(value: 0)

    func load(_: URL) throws -> Data {
        started.signal()
        releaseSignal.wait()
        completed.signal()
        return Data("obsolete".utf8)
    }

    func waitUntilStarted() -> Bool {
        started.wait(timeout: .now() + 1) == .success
    }

    func release() {
        releaseSignal.signal()
    }

    func waitUntilCompleted() -> Bool {
        completed.wait(timeout: .now() + 1) == .success
    }
}

private final class RendererAssetConsumer: URLSchemeLoadConsumer, @unchecked Sendable {
    private let lock = NSLock()
    private let completed = DispatchSemaphore(value: 0)
    private var data: Data?
    private var error: Error?

    var receivedData: Data? {
        lock.withLock { data }
    }

    var failure: Error? {
        lock.withLock { error }
    }

    func didReceive(_: URLResponse) {}

    func didReceive(_ data: Data) {
        lock.withLock { self.data = data }
    }

    func didFinish() {
        completed.signal()
    }

    func didFailWithError(_ error: Error) {
        lock.withLock { self.error = error }
        completed.signal()
    }

    func waitUntilCompleted(timeout: TimeInterval = 1) -> Bool {
        completed.wait(timeout: .now() + timeout) == .success
    }
}
