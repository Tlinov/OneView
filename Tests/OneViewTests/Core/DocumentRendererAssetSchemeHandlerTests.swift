import Foundation
@testable import OneView
import Testing

struct DocumentRendererAssetSchemeHandlerTests {
    @Test func runtimeComesOnlyFromTheOneViewResourceBundle() throws {
        let resolved = try DocumentRendererResource.url(
            named: "text-document-runtime.min.js"
        )

        #expect(resolved.isFileURL)
        #expect(resolved.path.hasPrefix(OneViewResourceBundle.shared.bundleURL.path + "/"))
    }

    @MainActor
    @Test func readsLazyAssetsAwayFromTheWebKitMainThread() async {
        let loader = RendererAssetLoaderProbe(data: Data("renderer".utf8))
        let consumer = RendererAssetConsumer()
        let handler = DocumentRendererAssetSchemeHandler(dataLoader: loader.load)
        defer { withExtendedLifetime(handler) {} }

        _ = handler.startLoad(request: Self.assetRequest, consumer: consumer)

        #expect(await consumer.waitUntilCompleted())
        #expect(await loader.waitUntilCompleted())
        #expect(loader.didRunOnMainThread == false)
        #expect(consumer.receivedData == Data("renderer".utf8))
        #expect(consumer.failure == nil)
    }

    @MainActor
    @Test func cancellationSuppressesDeliveryAfterAnInFlightRead() async {
        let loader = BlockingRendererAssetLoader()
        let consumer = RendererAssetConsumer()
        let handler = DocumentRendererAssetSchemeHandler(dataLoader: loader.load)
        defer { withExtendedLifetime(handler) {} }
        let load = handler.startLoad(request: Self.assetRequest, consumer: consumer)
        #expect(await loader.waitUntilStarted())

        load.cancel()
        loader.release()

        #expect(await loader.waitUntilCompleted())
        #expect(await !consumer.waitUntilCompleted(timeout: 0.1))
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

    func waitUntilCompleted() async -> Bool {
        await completed.waitOffMainThread()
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

    func waitUntilStarted() async -> Bool {
        await started.waitOffMainThread()
    }

    func release() {
        releaseSignal.signal()
    }

    func waitUntilCompleted() async -> Bool {
        await completed.waitOffMainThread()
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

    func waitUntilCompleted(timeout: TimeInterval = 1) async -> Bool {
        await completed.waitOffMainThread(timeout: timeout)
    }
}

private extension DispatchSemaphore {
    /// Keep the original deadline while other tests use the main actor.
    func waitOffMainThread(timeout: TimeInterval = 1) async -> Bool {
        let deadline = DispatchTime.now() + timeout
        return await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: self.wait(timeout: deadline) == .success)
            }
        }
    }
}
