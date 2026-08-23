import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

struct ViewerModelTests {
    @MainActor
    @Test func singleToggleHidesAndRestoresChrome() {
        let viewer = ViewerModel()

        viewer.toggleChrome()
        #expect(!viewer.showsChrome)

        viewer.toggleChrome()
        #expect(viewer.showsChrome)
    }

    @MainActor
    @Test func selectedImageLoadsWithoutWaitingForFolderDiscovery() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let selectedURL = directory.appendingPathComponent("selected.png")
        FileManager.default.createFile(atPath: selectedURL.path, contents: Data())
        let discovery = ControlledCatalogDiscovery()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ViewerTestDecoder()),
            presentationResolver: presentationResolverFixture(.raster),
            catalogDiscovery: discovery
        )

        viewer.open(selectedURL)

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while !viewer.isReady, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(viewer.isReady)
        await discovery.release()
    }

    @MainActor
    @Test func reopeningTheVisibleFileReloadsItsCurrentDiskVersion() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-reopen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("asset.png")
        try Data("first".utf8).write(to: url)
        let requests = DecodeRequests()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ViewerTestDecoder(requests: requests)),

            presentationResolver: presentationResolverFixture(.raster)
        )

        viewer.open(url)
        try await waitUntil { viewer.readyAssetID == url }
        #expect(await requests.totalCount == 1)

        try await Task.sleep(for: .milliseconds(10))
        try Data("second".utf8).write(to: url)
        viewer.open(url)
        try await waitUntil { await requests.totalCount == 2 }

        #expect(viewer.readyAssetID == url)
    }

    @MainActor
    @Test func navigatesEveryPageWithoutChangingTheSelectedFile() async throws {
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ViewerTestDecoder(frameCount: 3)),

            presentationResolver: presentationResolverFixture(.raster)
        )
        viewer.open(URL(fileURLWithPath: "/tmp/document.tiff"))
        try await waitUntil { viewer.isReady }

        viewer.showFrame(at: 2)
        #expect(viewer.readyFrameIndex == 0)
        try await waitUntil { viewer.readyFrameIndex == 2 }

        #expect(viewer.frameIndex == 2)
        #expect(viewer.frameCount == 3)
        #expect(viewer.canShowPreviousFrame)
        #expect(!viewer.canShowNextFrame)
    }

    @MainActor
    @Test func multiOpenRestoresTheRememberedPageOfItsInitialSelection() async throws {
        let first = URL(fileURLWithPath: "/tmp/remembered-first.tiff")
        let second = URL(fileURLWithPath: "/tmp/remembered-second.tiff")
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ViewerTestDecoder(frameCount: 3)),

            presentationResolver: presentationResolverFixture(.raster)
        )

        viewer.open(first)
        try await waitUntil { viewer.readyAssetID == first }
        viewer.showFrame(at: 2)
        try await waitUntil { viewer.readyFrameIndex == 2 }
        viewer.open([first, second])
        try await waitUntil { viewer.readyAssetID == first && viewer.readyFrameIndex == 2 }

        #expect(viewer.selectedIndex == 0)
        #expect(viewer.frameIndex == 2)
    }

    @MainActor
    @Test func removalRestoresTheRememberedPageOfTheSelectedSibling() async throws {
        let first = URL(fileURLWithPath: "/tmp/remove-before.tiff")
        let second = URL(fileURLWithPath: "/tmp/remove-after.tiff")
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ViewerTestDecoder(frameCount: 3)),

            presentationResolver: presentationResolverFixture(.raster)
        )

        viewer.open([first, second])
        try await waitUntil { viewer.readyAssetID == first }
        viewer.showNext()
        try await waitUntil { viewer.readyAssetID == second }
        viewer.showFrame(at: 2)
        try await waitUntil { viewer.readyFrameIndex == 2 }
        viewer.showPrevious()
        try await waitUntil { viewer.readyAssetID == first }
        let removed = try #require(viewer.selectedAsset)

        #expect(viewer.acceptRemovedFile(removed))
        try await waitUntil { viewer.readyAssetID == second && viewer.readyFrameIndex == 2 }
        #expect(viewer.frameIndex == 2)
    }

    @MainActor
    @Test func everyOpenEntryPointPublishesTheWholeRequestedSelection() {
        var openedSelections: [[URL]] = []
        let viewer = ViewerModel(documentOpened: { openedSelections.append($0) })
        let first = URL(fileURLWithPath: "/tmp/open-event-a.png")
        let second = URL(fileURLWithPath: "/tmp/open-event-b.png")

        viewer.open([first, second])
        viewer.open(first)

        #expect(openedSelections == [[first, second], [first]])
    }

    @MainActor
    @Test func removingTheCurrentFileSelectsTheClosestRemainingSibling() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let urls = ["01.png", "02.png", "03.png"].map(directory.appendingPathComponent)
        for url in urls {
            FileManager.default.createFile(atPath: url.path, contents: Data())
        }
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ViewerTestDecoder()),
            presentationResolver: presentationResolverFixture(.raster)
        )

        viewer.open(urls[1])
        try await waitUntil { viewer.readyAssetID == urls[1] && viewer.catalog.count == 3 }
        let removedAsset = try viewer.catalog[#require(viewer.selectedIndex)]

        #expect(await viewer.prepareForFileMutation(removedAsset))
        #expect(viewer.acceptRemovedFile(removedAsset))
        try await waitUntil { viewer.readyAssetID == urls[2] }

        #expect(viewer.catalog.map(\.url) == [urls[0], urls[2]])
        #expect(viewer.selectedIndex == 1)
    }

    @MainActor
    @Test func animationFrameTicksNeverRepublishViewerState() async throws {
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ViewerTestDecoder(frameCount: 4, frameDuration: 0.03)),

            presentationResolver: presentationResolverFixture(.raster)
        )
        viewer.open(URL(fileURLWithPath: "/tmp/ticker.gif"))
        try await waitUntil { viewer.readyFrameIndex == 0 }

        var stateRepublishes = -1
        let subscription = viewer.$state.sink { _ in stateRepublishes += 1 }
        defer { subscription.cancel() }
        try await waitUntil { viewer.frameIndex >= 2 }

        #expect(stateRepublishes == 0)
        #expect(viewer.readyFrameIndex == 0)
    }

    @MainActor
    @Test func selectingAnAnimatedFramePausesPlaybackAndJumpsDirectlyToIt() async throws {
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ViewerTestDecoder(frameCount: 4, frameDuration: 10)),

            presentationResolver: presentationResolverFixture(.raster)
        )
        viewer.open(URL(fileURLWithPath: "/tmp/animation.gif"))
        try await waitUntil { viewer.readyFrameIndex == 0 }

        viewer.showFrame(at: 3)
        try await waitUntil { viewer.frameIndex == 3 }

        #expect(!viewer.isAnimationPlaying)
        guard case let .presented(_, .raster(presentation)) = viewer.state else {
            Issue.record("Expected a raster presentation")
            return
        }
        #expect(presentation.playbackSession.targetFrameIndex == 3)
    }

    @MainActor
    @Test func navigationKeepsTheCurrentImageVisibleUntilItsReplacementIsReady() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let firstURL = directory.appendingPathComponent("01.png")
        let secondURL = directory.appendingPathComponent("02.png")
        FileManager.default.createFile(atPath: firstURL.path, contents: Data())
        FileManager.default.createFile(atPath: secondURL.path, contents: Data())
        let decodeGate = DecodeGate(blockedURL: secondURL)
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ViewerTestDecoder(frameCount: 3, decodeGate: decodeGate)),

            presentationResolver: presentationResolverFixture(.raster)
        )

        viewer.open(firstURL)
        try await waitUntil { viewer.readyAssetID == firstURL && viewer.catalog.count == 2 }

        viewer.showNext()
        try await Task.sleep(for: .milliseconds(20))

        #expect(viewer.readyAssetID == firstURL)
        #expect(!viewer.canShowNextFrame)
        viewer.showFrame(at: 2)
        await decodeGate.release()
        try await waitUntil { viewer.readyAssetID == secondURL }
        #expect(viewer.readyFrameIndex == 0)
    }

    @MainActor
    @Test func animatedMediaAdvancesAndCanBePaused() async throws {
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ViewerTestDecoder(frameCount: 2, frameDuration: 0.05)),

            presentationResolver: presentationResolverFixture(.raster)
        )
        viewer.open(URL(fileURLWithPath: "/tmp/animation.gif"))

        try await waitUntil { viewer.frameIndex == 1 }
        viewer.togglePlayback()
        let pausedFrame = viewer.frameIndex
        try await Task.sleep(for: .milliseconds(80))

        #expect(!viewer.isAnimationPlaying)
        #expect(viewer.frameIndex == pausedFrame)
    }

    @MainActor
    @Test func higherRenderDemandReloadsTheCurrentFrameOnce() async throws {
        let requests = DecodeRequests()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ViewerTestDecoder(
                sourcePixelSize: CGSize(width: 12000, height: 8000),
                requests: requests
            )),

            presentationResolver: presentationResolverFixture(.raster)
        )
        viewer.open(URL(fileURLWithPath: "/tmp/huge.tiff"))
        try await waitUntil { viewer.isReady }

        viewer.requestRender(maxPixelSize: 4096)
        try await waitUntil { await requests.contains(maxPixelSize: 4096) }

        #expect(await requests.count(maxPixelSize: 4096) == 1)
    }

    @MainActor
    @Test func cappedDecodeKeepsItsActualTierWithoutRepeatingTheSameDemand() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let requests = DecodeRequests()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ViewerTestDecoder(
                sourcePixelSize: CGSize(width: 12000, height: 8000),
                effectiveMaxPixelSize: 512,
                requests: requests
            )),
            presentationResolver: presentationResolverFixture(.raster)
        )
        let url = directory.appendingPathComponent("capped-detail.tiff")
        try Data().write(to: url)
        viewer.open(url)
        try await waitUntil { viewer.isReady }

        viewer.requestRender(maxPixelSize: 4096)
        try await waitUntil {
            viewer.completedImageDemand?.covers(
                assetID: url,
                frameIndex: 0,
                maxPixelSize: 4096
            ) == true
        }
        #expect(viewer.loadedMaxPixelSize == 512)

        let completedSmallerDemandCount = await requests.count(maxPixelSize: 2048)
        viewer.requestRender(maxPixelSize: 4096)
        viewer.requestRender(maxPixelSize: 2048)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await requests.count(maxPixelSize: 4096) == 1)
        #expect(await requests.count(maxPixelSize: 2048) == completedSmallerDemandCount)

        viewer.requestRender(maxPixelSize: 8192)
        try await waitUntil {
            viewer.completedImageDemand?.covers(
                assetID: url,
                frameIndex: 0,
                maxPixelSize: 8192
            ) == true
        }
        #expect(await requests.count(maxPixelSize: 8192) == 1)
        #expect(viewer.loadedMaxPixelSize == 512)
    }
}

extension ViewerModelTests {
    @MainActor
    @Test func textNavigationFlushesEditsBeforeChangingFiles() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-transition-\(UUID().uuidString).md")
        try Data("# First".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let loaded = try await TextDocumentLoader.loadDocument(url)
        let document = EditableTextDocument(
            url: url,
            format: loaded.format,
            source: loaded.source,
            fileSnapshot: loaded.fileSnapshot
        )
        let gate = TextDocumentTransitionGate()
        var transitioned = false
        document.replaceSource("# Saved before navigation")

        gate.perform(afterSaving: document) { transitioned = true }
        try await waitUntil { transitioned }

        #expect(try String(contentsOf: url, encoding: .utf8) == "# Saved before navigation")
    }

    @MainActor
    @Test func failedTextSaveKeepsTheDocumentVisible() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-transition-failure-\(UUID().uuidString).md")
        let document = EditableTextDocument(
            url: url,
            format: .markdown,
            source: "# First",
            writer: { _, _ in throw ViewerTextWriterError.failed }
        )
        let gate = TextDocumentTransitionGate()
        var transitioned = false
        document.replaceSource("# Must not be lost")

        gate.perform(afterSaving: document) { transitioned = true }
        try await waitUntil {
            if case .failed = document.saveState { return true }
            return false
        }

        #expect(!transitioned)
        #expect(document.source == "# Must not be lost")
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(3),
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
    var isReady: Bool {
        if case .presented(_, .raster) = state {
            true
        } else {
            false
        }
    }

    var readyFrameIndex: Int? {
        guard case let .presented(_, .raster(raster)) = state else { return nil }
        return raster.frame.index
    }

    var readyAssetID: URL? {
        guard case let .presented(asset, .raster(_)) = state else { return nil }
        return asset.id
    }

    var textDocument: EditableTextDocument? {
        guard case let .presented(_, .text(presentation)) = state else { return nil }
        return presentation.document
    }
}

private actor ControlledCatalogDiscovery: FolderCatalogDiscovering {
    private var isReleased = false
    private var continuations: [CheckedContinuation<Void, Never>] = []

    func discover(
        containing selectedURL: URL,
        behavior _: ViewerBehaviorSnapshot
    ) async -> FolderCatalog {
        await waitUntilReleased()
        return FolderCatalog(
            selectedURL: selectedURL,
            candidates: FolderCatalog.candidates(containing: selectedURL) ?? [],
            mode: .allSupported,
            assignedExtensions: []
        )
    }

    func release() {
        isReleased = true
        continuations.forEach { $0.resume() }
        continuations.removeAll()
    }

    private func waitUntilReleased() async {
        guard !isReleased else { return }
        await withCheckedContinuation { continuation in
            if isReleased {
                continuation.resume()
            } else {
                continuations.append(continuation)
            }
        }
    }
}

private actor DecodeRequests {
    private var maxPixelSizes: [Int] = []

    func record(maxPixelSize: Int) {
        maxPixelSizes.append(maxPixelSize)
    }

    func contains(maxPixelSize: Int) -> Bool {
        maxPixelSizes.contains(maxPixelSize)
    }

    func count(maxPixelSize: Int) -> Int {
        maxPixelSizes.count(where: { $0 == maxPixelSize })
    }

    var totalCount: Int {
        maxPixelSizes.count
    }
}

private actor DecodeGate {
    private let blockedURL: URL
    private var isReleased = false
    private var continuations: [CheckedContinuation<Void, Never>] = []

    init(blockedURL: URL) {
        self.blockedURL = blockedURL
    }

    func waitIfNeeded(for url: URL) async {
        guard url == blockedURL, !isReleased else { return }
        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func release() {
        isReleased = true
        continuations.forEach { $0.resume() }
        continuations.removeAll()
    }
}

private struct ViewerTestDecoder: RasterDecoder {
    var frameCount = 1
    var frameDuration: TimeInterval?
    var sourcePixelSize = CGSize(width: 2, height: 1)
    var effectiveMaxPixelSize: Int?
    var requests: DecodeRequests?
    var decodeGate: DecodeGate?

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        await decodeGate?.waitIfNeeded(for: url)
        await requests?.record(maxPixelSize: maxPixelSize)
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
            sourceGeometry: .pixels(sourcePixelSize),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: frameCount,
            frameDuration: frameDuration,
            temporalModel: frameDuration == nil
                ? (frameCount == 1 ? .still : .pages(count: frameCount))
                : .animation(RasterFrameTimeline(count: frameCount)),
            effectiveMaxPixelSize: effectiveMaxPixelSize
        )
    }
}

private enum ViewerTextWriterError: Error {
    case failed
}
