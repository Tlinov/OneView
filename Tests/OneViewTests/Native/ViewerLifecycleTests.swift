import AppKit
import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

struct ViewerLifecycleTests {
    @MainActor
    @Test func displayUpdatesDoNotDiscardCurrentDetailDemand() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-detail-demand-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("detail-pages.tiff")
        try Data().write(to: sourceURL)
        let requests = RenderDemandRequests()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: RenderDemandDecoder(requests: requests)),
            presentationResolver: presentationResolverFixture(.raster)
        )
        viewer.updateRenderViewport(size: CGSize(width: 1512, height: 982), backingScale: 2)
        viewer.open(sourceURL)
        try await requests.waitFor(frame: 0, maxPixelSize: 3072, timeout: .seconds(30))

        viewer.requestRender(maxPixelSize: 6144)
        try await requests.waitFor(frame: 0, maxPixelSize: 6144, timeout: .seconds(30))

        viewer.updateRenderViewport(size: CGSize(width: 400, height: 300), backingScale: 1)
        viewer.showFrame(at: 1)
        try await requests.waitFor(frame: 1, maxPixelSize: 6144, timeout: .seconds(30))

        #expect(await !requests.contains(frame: 1, maxPixelSize: 1024))
    }

    @MainActor
    @Test func imageAndEmptyStatesTerminateWithoutAsyncPreparation() {
        #expect(!ViewerModel().requiresTerminationPreparation)
    }

    @MainActor
    @Test func terminationPreparationSynchronizesAndFlushesTheVisibleEditor() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-termination-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("# Before".utf8).write(to: url)
        let viewer = ViewerModel()
        viewer.open(url)
        try await waitUntil { viewer.visibleTextDocument != nil }
        let presentation = try #require(viewer.currentTextPresentation)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }
        window.contentView = presentation.surface.canvasView
        NativeTestApplication.order(window)
        try await replaceAllText(
            in: presentation.surface.webView,
            with: "# Saved on quit"
        )

        #expect(viewer.requiresTerminationPreparation)
        #expect(await viewer.prepareForTermination())
        #expect(viewer.requiresTerminationPreparation)
        #expect(try String(contentsOf: url, encoding: .utf8) == "# Saved on quit")
    }

    @MainActor
    @Test func outgoingCanvasCannotCancelOrDowngradeTheIncomingAssetLoad() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-navigation-race-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = directory.appendingPathComponent("01.png")
        let secondURL = directory.appendingPathComponent("02.png")
        FileManager.default.createFile(atPath: firstURL.path, contents: Data())
        FileManager.default.createFile(atPath: secondURL.path, contents: Data())
        let probe = NavigationRaceProbe(blockedURL: secondURL)
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: NavigationRaceDecoder(
                probe: probe,
                failingURL: secondURL
            )),
            presentationResolver: presentationResolverFixture(.raster)
        )

        viewer.open(firstURL)
        try await waitUntil { viewer.visibleReadyAssetID == firstURL && viewer.catalog.count == 2 }
        let outgoingPlayback = try #require(viewer.visibleRasterPlaybackSession)
        viewer.showNext()
        try await waitUntil {
            await probe.count(url: secondURL, maxPixelSize: ImageRenderPolicy.prefetchMaxPixelSize) == 1
        }

        viewer.requestRender(maxPixelSize: 6144, for: .asset(firstURL))
        try await Task.sleep(for: .milliseconds(30))

        #expect(await probe.count(url: secondURL, maxPixelSize: 6144) == 0)
        await probe.release()
        try await waitUntil { viewer.replacementFailure?.asset.id == secondURL }
        #expect(viewer.visibleReadyAssetID == firstURL)
        #expect(viewer.visibleRasterPlaybackSession === outgoingPlayback)
        #expect(!outgoingPlayback.isInvalidated)
        #expect(viewer.pendingAsset == nil)
        #expect(
            await probe.count(
                url: secondURL,
                maxPixelSize: ImageRenderPolicy.prefetchMaxPixelSize
            ) == 1
        )
    }

    @MainActor
    @Test func failedAnimatedFrameKeepsTheVisibleFrameAndStopsPlayback() async throws {
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: FailingAnimatedFrameDecoder()),
            presentationResolver: presentationResolverFixture(.raster)
        )
        viewer.open(URL(fileURLWithPath: "/tmp/failing-animation.gif"))
        try await waitUntil { viewer.visibleReadyFrameIndex == 0 }

        viewer.showFrame(at: 1)
        try await waitUntil { viewer.frameIndex == 0 }

        #expect(viewer.frameIndex == 0)
        #expect(viewer.visibleReadyFrameIndex == 0)
    }

    @MainActor
    @Test func failedDocumentPageKeepsTheVisiblePage() async throws {
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: FailingDocumentPageDecoder()),
            presentationResolver: presentationResolverFixture(.raster)
        )
        viewer.open(URL(fileURLWithPath: "/tmp/failing-pages.tiff"))
        try await waitUntil { viewer.visibleReadyFrameIndex == 0 }

        viewer.showFrame(at: 1)
        try await waitUntil { viewer.frameIndex == 0 }

        #expect(viewer.visibleReadyFrameIndex == 0)
        #expect(viewer.frameCount == 2)
    }

    @MainActor
    @Test func hiddenViewerSuspendsAnimatedPlayback() async throws {
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: StableAnimatedFrameDecoder()),
            presentationResolver: presentationResolverFixture(.raster)
        )
        viewer.open(URL(fileURLWithPath: "/tmp/hidden-animation.gif"))
        try await waitUntil { viewer.visibleReadyFrameIndex == 0 }

        viewer.suspendPlayback()
        try await Task.sleep(for: .milliseconds(80))

        #expect(!viewer.isAnimationPlaying)
        #expect(viewer.frameIndex == 0)
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(5),
        _ condition: @escaping @MainActor () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while await !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await condition())
    }
}

private extension ViewerModel {
    var visibleTextDocument: EditableTextDocument? {
        guard case let .presented(_, .text(presentation)) = state else { return nil }
        return presentation.document
    }

    var visibleReadyAssetID: URL? {
        guard case let .presented(asset, .raster(_)) = state else { return nil }
        return asset.id
    }

    var visibleReadyFrameIndex: Int? {
        guard case let .presented(_, .raster(raster)) = state else { return nil }
        return raster.frame.index
    }

    var visibleRasterPlaybackSession: RasterPlaybackSession? {
        guard case let .presented(_, .raster(presentation)) = state else { return nil }
        return presentation.playbackSession
    }
}

private actor RenderDemandRequests {
    private struct Waiter {
        let frame: Int
        let maxPixelSize: Int
        let continuation: CheckedContinuation<Void, Error>
        let deadline: Task<Void, Never>
    }

    private var values: [(frame: Int, maxPixelSize: Int)] = []
    private var waiters: [UUID: Waiter] = [:]

    func record(frame: Int, maxPixelSize: Int) {
        values.append((frame, maxPixelSize))
        let accepted = waiters.compactMap { id, waiter in
            waiter.frame == frame && waiter.maxPixelSize == maxPixelSize ? id : nil
        }
        for id in accepted {
            guard let waiter = waiters.removeValue(forKey: id) else { continue }
            waiter.deadline.cancel()
            waiter.continuation.resume()
        }
    }

    func contains(frame: Int, maxPixelSize: Int) -> Bool {
        values.contains { $0.frame == frame && $0.maxPixelSize == maxPixelSize }
    }

    func waitFor(frame: Int, maxPixelSize: Int, timeout: Duration) async throws {
        guard !contains(frame: frame, maxPixelSize: maxPixelSize) else { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let deadline = Task { [weak self] in
                    do {
                        try await Task.sleep(for: timeout)
                    } catch {
                        return
                    }
                    await self?.expire(id)
                }
                waiters[id] = Waiter(
                    frame: frame,
                    maxPixelSize: maxPixelSize,
                    continuation: continuation,
                    deadline: deadline
                )
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func expire(_ id: UUID) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.continuation.resume(throwing: RenderDemandWaitError.timedOut(
            expectedFrame: waiter.frame,
            expectedMaxPixelSize: waiter.maxPixelSize,
            observed: values
        ))
    }

    private func cancel(_ id: UUID) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.deadline.cancel()
        waiter.continuation.resume(throwing: CancellationError())
    }
}

private enum RenderDemandWaitError: LocalizedError {
    case timedOut(
        expectedFrame: Int,
        expectedMaxPixelSize: Int,
        observed: [(frame: Int, maxPixelSize: Int)]
    )

    var errorDescription: String? {
        switch self {
        case let .timedOut(frame, maxPixelSize, observed):
            "Expected frame \(frame) at \(maxPixelSize) px; observed \(observed)."
        }
    }
}

private struct RenderDemandDecoder: RasterDecoder {
    let requests: RenderDemandRequests

    func decode(_: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        await requests.record(frame: frameIndex, maxPixelSize: maxPixelSize)
        let context = CGContext(
            data: nil,
            width: 2,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return RasterDecode(
            image: context.makeImage()!,
            sourceGeometry: .points(CGSize(width: 400, height: 300)),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 2,
            frameDuration: nil,
            temporalModel: .pages(count: 2)
        )
    }
}

private actor NavigationRaceProbe {
    private let blockedURL: URL
    private var requests: [(url: URL, maxPixelSize: Int)] = []
    private var isReleased = false
    private var continuations: [CheckedContinuation<Void, Never>] = []

    init(blockedURL: URL) {
        self.blockedURL = blockedURL
    }

    func recordAndWaitIfNeeded(url: URL, maxPixelSize: Int) async {
        requests.append((url, maxPixelSize))
        guard url == blockedURL, !isReleased else { return }
        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func count(url: URL, maxPixelSize: Int) -> Int {
        requests.count { $0.url == url && $0.maxPixelSize == maxPixelSize }
    }

    func release() {
        isReleased = true
        continuations.forEach { $0.resume() }
        continuations.removeAll()
    }
}

private struct NavigationRaceDecoder: RasterDecoder {
    struct ExpectedFailure: LocalizedError {
        var errorDescription: String? {
            "Expected navigation decode failure"
        }
    }

    let probe: NavigationRaceProbe
    let failingURL: URL

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        await probe.recordAndWaitIfNeeded(url: url, maxPixelSize: maxPixelSize)
        try Task.checkCancellation()
        if url == failingURL {
            throw ExpectedFailure()
        }
        let context = CGContext(
            data: nil,
            width: 2,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return RasterDecode(
            image: context.makeImage()!,
            sourceGeometry: .points(CGSize(width: 2, height: 1)),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 1,
            frameDuration: nil,
            temporalModel: .still
        )
    }
}

private struct FailingAnimatedFrameDecoder: RasterDecoder {
    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> RasterDecode {
        guard frameIndex == 0 else { throw PresentationPreparationError.unsupported }
        return try StableAnimatedFrameDecoder().decodeImage(frameIndex: frameIndex)
    }
}

private struct FailingDocumentPageDecoder: RasterDecoder {
    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> RasterDecode {
        guard frameIndex == 0 else { throw PresentationPreparationError.renderingFailed }
        let context = CGContext(
            data: nil,
            width: 2,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return RasterDecode(
            image: context.makeImage()!,
            sourceGeometry: .points(CGSize(width: 2, height: 1)),
            formatName: "TEST",
            frameIndex: 0,
            frameCount: 2,
            frameDuration: nil,
            temporalModel: .pages(count: 2)
        )
    }
}

private struct StableAnimatedFrameDecoder: RasterDecoder {
    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> RasterDecode {
        try decodeImage(frameIndex: frameIndex)
    }

    func decodeImage(frameIndex: Int) throws -> RasterDecode {
        let context = CGContext(
            data: nil,
            width: 2,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return RasterDecode(
            image: context.makeImage()!,
            sourceGeometry: .points(CGSize(width: 2, height: 1)),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 2,
            frameDuration: 10,
            temporalModel: .animation(RasterFrameTimeline(count: 2))
        )
    }
}
