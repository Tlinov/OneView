import AppKit
import Combine
import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

struct ViewerBehaviorIntegrationTests {
    @MainActor
    @Test func explicitMultiOpenRemainsExactWhenFolderPreferencesChange() async throws {
        let preferences = OneViewPreferences()
        let discovery = BehaviorCatalogDiscoveryProbe()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: BehaviorTestDecoder()),
            presentationResolver: presentationResolverFixture(.raster),
            catalogDiscovery: discovery,
            preferences: preferences
        )
        let first = URL(fileURLWithPath: "/tmp/exact-selection.png")
        let second = URL(fileURLWithPath: "/tmp/exact-selection.txt")

        viewer.open([first, second])
        preferences.folderNavigationMode = .allSupported
        try await waitUntil { viewer.behavior.folderNavigationMode == .allSupported }
        try await Task.sleep(for: .milliseconds(20))

        #expect(viewer.catalog.map(\.url) == [first, second])
        #expect(await discovery.callCount == 0)
    }

    @MainActor
    @Test func folderRebuildKeepsTheVisibleEditableDocument() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-catalog-rebuild-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let textURL = directory.appendingPathComponent("01.md")
        let videoURL = directory.appendingPathComponent("02.mov")
        try Data("# Original".utf8).write(to: textURL)
        try Data().write(to: videoURL)
        let preferences = OneViewPreferences()
        let viewer = ViewerModel(preferences: preferences)

        viewer.open(textURL)
        try await waitUntil { viewer.behaviorTextDocument?.url == textURL && viewer.catalog.count == 1 }
        let document = try #require(viewer.behaviorTextDocument)
        document.replaceSource("# Unsaved edit")
        let presentationSessionID = try #require(viewer.selectedAsset?.presentationSessionID)

        preferences.folderNavigationMode = .allSupported
        try await waitUntil {
            viewer.catalog.count == 2
                && viewer.behavior.folderNavigationMode == .allSupported
        }

        #expect(viewer.behaviorTextDocument === document)
        #expect(viewer.behaviorTextDocument?.source == "# Unsaved edit")
        #expect(viewer.selectedAsset?.url == textURL)
        #expect(viewer.selectedAsset?.presentationSessionID == presentationSessionID)
    }

    @MainActor
    @Test func folderRebuildKeepsTheVisibleDocumentPage() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-page-rebuild-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pdfURL = directory.appendingPathComponent("01.tiff")
        let textURL = directory.appendingPathComponent("02.txt")
        try Data().write(to: pdfURL)
        try Data("Text".utf8).write(to: textURL)
        let preferences = OneViewPreferences()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: BehaviorTestDecoder(frameCount: 3)),
            presentationResolver: presentationResolverFixture(.raster),
            preferences: preferences
        )

        viewer.open(pdfURL)
        try await waitUntil { viewer.behaviorReadyAssetID == pdfURL }
        viewer.showFrame(at: 2)
        try await waitUntil { viewer.behaviorReadyFrameIndex == 2 }

        preferences.folderNavigationMode = .allSupported
        try await waitUntil { viewer.catalog.count == 2 }

        #expect(viewer.behaviorReadyAssetID == pdfURL)
        #expect(viewer.behaviorReadyFrameIndex == 2)
        #expect(viewer.frameIndex == 2)
    }

    @MainActor
    @Test func animationAutoplayChangeAppliesToTheNextOpenedFile() async throws {
        let preferences = OneViewPreferences()
        preferences.autoplayAnimations = false
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: BehaviorTestDecoder(frameCount: 3, frameDuration: 0.03)),
            presentationResolver: presentationResolverFixture(.raster),
            preferences: preferences
        )
        let first = URL(fileURLWithPath: "/tmp/autoplay-first.gif")
        let second = URL(fileURLWithPath: "/tmp/autoplay-second.gif")

        viewer.open(first)
        try await waitUntil { viewer.behaviorReadyAssetID == first }
        try await Task.sleep(for: .milliseconds(80))
        #expect(viewer.frameIndex == 0)
        #expect(!viewer.isAnimationPlaying)

        preferences.autoplayAnimations = true
        try await waitUntil { viewer.behavior.autoplayAnimations }
        #expect(!viewer.isAnimationPlaying)

        viewer.open(second)
        try await waitUntil { viewer.behaviorReadyAssetID == second && viewer.frameIndex > 0 }
        #expect(viewer.isAnimationPlaying)
    }

    @MainActor
    @Test func videoAutoplayChangeAppliesToTheNextOpenedFile() async throws {
        let source = try #require(Bundle.module.url(
            forResource: "video-playback",
            withExtension: "mov",
            subdirectory: "Fixtures"
        ))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-video-autoplay-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("01.mov")
        let second = directory.appendingPathComponent("02.mov")
        try FileManager.default.copyItem(at: source, to: first)
        try FileManager.default.copyItem(at: source, to: second)
        let preferences = OneViewPreferences()
        let viewer = ViewerModel(preferences: preferences)
        let preparationHost = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 640, height: 480)
        )
        let window = NSWindow(
            contentRect: preparationHost.bounds,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = preparationHost
        NativeTestApplication.order(window)
        let pendingMount = viewer.pending.$candidate.sink { candidate in
            preparationHost.mount(candidate?.presentation)
        }
        defer {
            pendingMount.cancel()
            preparationHost.mount(nil)
            viewer.suspendPlayback()
            window.orderOut(nil)
        }

        viewer.open(first)
        try await waitUntil { viewer.behaviorVideoAssetID == first }
        try await Task.sleep(for: .milliseconds(80))
        #expect(viewer.behaviorVideoPlayback?.currentTime == 0)

        preferences.autoplayVideos = true
        try await waitUntil { viewer.behavior.autoplayVideos }
        #expect(viewer.behaviorVideoPlayback?.currentTime == 0)

        viewer.open(second)
        try await waitUntil {
            viewer.behaviorVideoAssetID == second
                && (viewer.behaviorVideoPlayback?.currentTime ?? 0) > 0.01
        }
        #expect((viewer.behaviorVideoPlayback?.currentTime ?? 0) > 0)
    }

    @MainActor
    @Test func singleClickSettingAppliesImmediately() {
        let preferences = OneViewPreferences()
        let viewer = ViewerModel(preferences: preferences)

        #expect(!viewer.showsChrome)

        viewer.handlePrimaryMediaClick()
        #expect(viewer.showsChrome)

        preferences.singleClickTogglesChrome = false
        viewer.handlePrimaryMediaClick()
        #expect(viewer.showsChrome)

        preferences.singleClickTogglesChrome = true
        viewer.handlePrimaryMediaClick()
        #expect(!viewer.showsChrome)
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(10),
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
    var behaviorReadyFrameIndex: Int? {
        guard case let .presented(_, .raster(raster)) = state else { return nil }
        return raster.frame.index
    }

    var behaviorReadyAssetID: URL? {
        guard case let .presented(asset, .raster(_)) = state else { return nil }
        return asset.id
    }

    var behaviorTextDocument: EditableTextDocument? {
        guard case let .presented(_, .text(presentation)) = state else { return nil }
        return presentation.document
    }

    var behaviorVideoAssetID: URL? {
        guard case let .presented(asset, .video(_)) = state else { return nil }
        return asset.id
    }

    var behaviorVideoPlayback: VideoPlaybackController? {
        guard case let .presented(_, .video(playback)) = state else { return nil }
        return playback
    }
}

private actor BehaviorCatalogDiscoveryProbe: FolderCatalogDiscovering {
    private(set) var callCount = 0

    func discover(
        containing selectedURL: URL,
        behavior _: ViewerBehaviorSnapshot
    ) -> FolderCatalog {
        callCount += 1
        return FolderCatalog(
            selectedURL: selectedURL,
            candidates: FolderCatalog.candidates(containing: selectedURL) ?? [],
            mode: .allSupported,
            assignedExtensions: []
        )
    }
}

private struct BehaviorTestDecoder: RasterDecoder {
    var frameCount = 1
    var frameDuration: TimeInterval?

    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> RasterDecode {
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
            sourceGeometry: .pixels(CGSize(width: 2, height: 1)),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: frameCount,
            frameDuration: frameDuration,
            temporalModel: frameDuration == nil
                ? (frameCount == 1 ? .still : .pages(count: frameCount))
                : .animation(RasterFrameTimeline(count: frameCount))
        )
    }
}
