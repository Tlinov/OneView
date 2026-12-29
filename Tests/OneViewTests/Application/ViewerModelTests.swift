import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

struct ViewerModelTests {
    @MainActor
    @Test func changingTheColdFileUpdatesItsNameEvenWhileTheStatusStaysVisible() {
        let viewer = ViewerModel()
        let first = ImageAsset(url: URL(fileURLWithPath: "/tmp/first.svg"))
        let second = ImageAsset(url: URL(fileURLWithPath: "/tmp/second.svg"))
        viewer.publishPendingAsset(first)
        var updates = 0
        let observation = viewer.objectWillChange.sink { updates += 1 }
        defer { observation.cancel() }
        viewer.publishPendingAsset(second)
        #expect(updates == 1)
        #expect(viewer.showsOpeningStatus)
        #expect(viewer.coldPendingAsset?.name == second.name)
        viewer.publishPendingAsset(nil)
        #expect(updates == 2)
        #expect(!viewer.showsOpeningStatus)
        #expect(viewer.coldPendingAsset == nil)
    }

    @MainActor
    @Test func singleTogglePinsUnpinsAndDismissesNavigationHint() async throws {
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ViewerTestDecoder()),
            presentationResolver: presentationResolverFixture(.raster)
        )

        #expect(!viewer.showsChrome)
        #expect(viewer.showsWindowButtons)

        viewer.open(URL(fileURLWithPath: "/tmp/seamless-chrome.png"))
        try await requireRasterOpening(viewer)

        #expect(!viewer.showsChrome)
        #expect(!viewer.showsTopHeader)
        #expect(!viewer.showsWindowButtons)

        viewer.flashNavigationHeaderHint()
        #expect(viewer.showsTopHeader)
        #expect(!viewer.showsWindowButtons)

        viewer.toggleChrome()
        #expect(!viewer.showsChrome)
        #expect(!viewer.showsTopHeader)

        viewer.toggleChrome()
        #expect(viewer.showsChrome)
        #expect(viewer.showsTopHeader)
        #expect(viewer.showsWindowButtons)

        viewer.toggleChrome()
        #expect(!viewer.showsChrome)
        #expect(!viewer.showsTopHeader)
        #expect(!viewer.showsWindowButtons)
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

        try await waitUntil(timeout: .seconds(10)) { viewer.isReady }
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
        try await requireRasterOpening(viewer)
        #expect(viewer.readyAssetID == url)
        #expect(await requests.totalCount == 1)

        try await Task.sleep(for: .milliseconds(10))
        try Data("second".utf8).write(to: url)
        viewer.open(url)
        try await requireRasterOpening(viewer)
        #expect(await requests.totalCount == 2)

        #expect(viewer.readyAssetID == url)
    }

    @MainActor
    @Test func navigatesEveryPageWithoutChangingTheSelectedFile() async throws {
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ViewerTestDecoder(frameCount: 3)),

            presentationResolver: presentationResolverFixture(.raster)
        )
        viewer.open(URL(fileURLWithPath: "/tmp/document.tiff"))
        try await requireRasterOpening(viewer)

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
        try await requireRasterOpening(viewer)
        #expect(viewer.readyAssetID == first)
        viewer.showFrame(at: 2)
        try await waitUntil { viewer.readyFrameIndex == 2 }
        viewer.open([first, second])
        try await requireRasterOpening(viewer)
        #expect(viewer.readyAssetID == first && viewer.readyFrameIndex == 2)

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
        try await requireRasterOpening(viewer)
        #expect(viewer.readyAssetID == first)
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
        try await requireRasterOpening(viewer)
        #expect(viewer.readyFrameIndex == 0)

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
        try await requireRasterOpening(viewer)
        #expect(viewer.readyFrameIndex == 0)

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
        try await requireRasterOpening(viewer)

        try await waitUntil { viewer.frameIndex == 1 }
        viewer.togglePlayback()
        let pausedFrame = viewer.frameIndex
        try await Task.sleep(for: .milliseconds(80))

        #expect(!viewer.isAnimationPlaying)
        #expect(viewer.frameIndex == pausedFrame)
    }
}

extension ViewerModelTests {
    @MainActor
    @Test func cancellingReplacementRestoresTheCatalogAndReadingPageAndRejectsLateCompletion() async throws {
        let first = URL(fileURLWithPath: "/tmp/cancel-reading-first.tiff")
        let second = URL(fileURLWithPath: "/tmp/cancel-reading-second.tiff")
        let gate = DecodeGate(blockedURL: second)
        let viewer = ViewerModel(pipeline: RasterPipeline(decoder: ViewerTestDecoder(frameCount: 3, decodeGate: gate)),
                                 presentationResolver: presentationResolverFixture(.raster))
        viewer.open([first, second])
        try await requireRasterOpening(viewer)
        #expect(viewer.readyAssetID == first)
        viewer.showFrame(at: 2)
        try await waitUntil { viewer.readyFrameIndex == 2 }
        let session = viewer.browsingSessionID
        viewer.showNext()
        #expect(viewer.selectedAsset?.url == second)
        #expect(!viewer.showsOpeningStatus)
        try await waitUntil { viewer.showsOpeningStatus }
        #expect(viewer.readyAssetID == first)
        viewer.cancelOpening()
        #expect(viewer.selectedAsset?.url == first)
        #expect(viewer.catalog.map(\.url) == [first, second])
        #expect(viewer.browsingSessionID == session)
        #expect(viewer.frameIndex == 2)
        #expect(viewer.navigationFrameIndex == 2)
        #expect(!viewer.showsOpeningStatus)
        #expect(viewer.pendingAsset == nil)
        await gate.release()
        try await Task.sleep(for: .milliseconds(30))
        #expect(viewer.readyAssetID == first)
        #expect(viewer.readyFrameIndex == 2)
    }
}

extension ViewerModelTests {
    @MainActor
    @Test func positionLookupTracksTheExactSessionAndRejectsAmbiguousFallbacks() {
        let viewer = ViewerModel()
        let url = URL(fileURLWithPath: "/tmp/first.jpg")
        let visible = ImageAsset(url: url)
        let other = ImageAsset(url: URL(fileURLWithPath: "/tmp/other.jpg"))
        viewer.publishState(.failed(visible, "test"))
        viewer.publishSelectedIndex(0)
        viewer.publishCatalog([other, ImageAsset(url: url)])
        #expect(viewer.visibleFileContext?.position == 2)
        #expect(viewer.positionLookup?.index == 1)
        viewer.publishCatalog([ImageAsset(url: url), other, ImageAsset(url: url)])
        #expect(viewer.positionLookup == nil)
        #expect(viewer.visibleFileContext?.position == nil)
        #expect(viewer.fileMutationTarget(for: visible) == nil)
        viewer.publishCatalog([ImageAsset(url: url), other, visible])
        #expect(viewer.visibleFileContext?.position == 3)
        viewer.publishSelectedIndex(2)
        #expect(viewer.visibleFileContext?.position == 3)
    }
}
