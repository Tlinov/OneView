import AppKit
import ImageIO
@testable import OneView
@testable import OneViewApplication
import SwiftUI
import Testing
import UniformTypeIdentifiers

@MainActor
@Suite(.serialized)
struct RasterRegressionTests {
    @Test func replacingGIFAdoptsItsContainerAndTimelineTogetherWithPausedFirstFrame() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("replace.gif")
        try write(url, type: .gif, size: (320, 180), count: 2)
        let preferences = OneViewPreferences()
        preferences.autoplayAnimations = true
        let viewer = ViewerModel(preferences: preferences)
        defer { viewer.suspendPlayback() }
        viewer.open(url)
        try await wait { viewer.frameCount == 2 && viewer.isAnimationPlaying }
        viewer.togglePlayback()
        let first = try #require(viewer.currentAnimatedRasterPresentation)
        let asset = try #require(viewer.selectedAsset)
        let retiredCanvas = MediaPresentationID(asset: asset, raster: first)
        try write(url, type: .gif, size: (300, 600), count: 4)
        viewer.showNextFrame()
        try await wait { viewer.frameCount == 4 && viewer.pendingAsset == nil }
        let replacement = try #require(viewer.currentAnimatedRasterPresentation)
        #expect(first.playbackSession !== replacement.playbackSession)
        #expect(first.decode.sourceFingerprint != replacement.decode.sourceFingerprint)
        #expect(replacement.container.sourceGeometry.size == CGSize(width: 300, height: 600))
        #expect(viewer.frameIndex == 0)
        #expect(!viewer.isAnimationPlaying)
        let demand = viewer.renderMaxPixelSize
        viewer.requestRender(maxPixelSize: demand + 512, for: retiredCanvas)
        #expect(viewer.renderMaxPixelSize == demand)
        viewer.showFrame(at: 3)
        try await wait { viewer.frameIndex == 3 }
        #expect(replacement.playbackSession.visibleFrame?.image.height == 600)
        #expect(!viewer.isAnimationPlaying)
    }

    @Test(arguments: [false, true])
    func renameResumesOnlyTheSameAnimation(alsoReplaced: Bool) async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("source.gif")
        let renamed = directory.appendingPathComponent("moved.gif")
        try write(original, type: .gif, size: (320, 180), count: 2)
        let preferences = OneViewPreferences()
        preferences.autoplayAnimations = true
        let viewer = ViewerModel(preferences: preferences)
        defer { viewer.suspendPlayback() }
        viewer.open(original)
        try await wait { viewer.frameCount == 2 && viewer.isAnimationPlaying }
        let owner = try #require(viewer.currentAnimatedRasterPresentation?.playbackSession)
        let asset = try #require(viewer.selectedAsset)
        try FileManager.default.moveItem(at: original, to: renamed)
        if alsoReplaced { try write(renamed, type: .gif, size: (300, 600), count: 4) }
        try #require(viewer.acceptMovedFile(asset, to: renamed))
        #expect(viewer.isAnimationPlaying == !alsoReplaced)
        if alsoReplaced {
            viewer.showNextFrame()
            try await wait { viewer.frameCount == 4 && viewer.pendingAsset == nil }
            #expect(viewer.currentAnimatedRasterPresentation?.playbackSession !== owner)
            #expect(!viewer.isAnimationPlaying)
        } else {
            let frame = viewer.frameIndex
            try await wait { viewer.frameIndex != frame }
            #expect(viewer.currentAnimatedRasterPresentation?.playbackSession === owner)
            #expect(viewer.isAnimationPlaying)
        }
        let presentation = try #require(viewer.currentAnimatedRasterPresentation)
        #expect(presentation.decode.sourceFingerprint == FileContentFingerprint.make(for: renamed))
        #expect(viewer.visibleFileContext?.asset.id == renamed.standardizedFileURL)
    }

    @Test func eachTIFFPageCompletesItsHandoffIncludingBackAndReopen() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("pages.tiff")
        try write(url, type: .tiff, size: (2600, 1000), count: 3)
        let viewer = ViewerModel()
        let controls = ViewerControls()
        var mounted: [Int] = []
        let screen = ViewerScreen(viewer: viewer, controls: controls, acceptedPresentationDidMount: { _, prepared in
            if case let .raster(raster) = prepared { mounted.append(raster.frame.index) }
        })
        let host = NSHostingView(rootView: screen.environmentObject(viewer).environmentObject(controls))
        host.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        func layout() {
            host.needsLayout = true
            host.layoutSubtreeIfNeeded()
        }
        func waitForPage(_ index: Int, receipts: Int) async throws {
            try await wait {
                layout()
                guard case let .presented(_, .raster(visible)) = viewer.visibleFileState else { return false }
                return mounted.count == receipts && visible.frame.index == index
                    && viewer.frameIndex == index && viewer.presentationHandoff == nil
            }
        }
        viewer.open(url)
        try await waitForPage(0, receipts: 1)
        let scroll = try #require(canvas(in: host))
        scroll.showActualSize()
        viewer.showNextFrame()
        try await waitForPage(1, receipts: 2)
        viewer.requestRender(maxPixelSize: 3072)
        try await wait {
            layout()
            guard case let .presented(_, .raster(raster)) = viewer.visibleFileState else { return false }
            return raster.frame.index == 1 && raster.frame.image.width == 2600
        }
        viewer.showPreviousFrame()
        try await waitForPage(0, receipts: 3)
        #expect(canvas(in: host) === scroll)
        #expect(scroll.magnification == 1)
        viewer.open(url)
        try await waitForPage(0, receipts: 4)
        #expect(mounted == [0, 1, 0, 0])
    }

    @Test func oldCanvasDemandDoesNotStealAnExplicitSameURLReopen() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("reload.tiff")
        try write(url, type: .tiff, size: (2600, 400), count: 1)
        let viewer = ViewerModel()
        viewer.open(url)
        try await wait { viewer.pendingAsset == nil && viewer.frameCount == 1 }
        guard case let .presented(old, .raster(raster)) = viewer.state else {
            Issue.record("Initial view must be mounted")
            return
        }
        viewer.open(url)
        #expect(viewer.pendingAsset != nil)
        viewer.requestRender(maxPixelSize: 4096, for: MediaPresentationID(asset: old, raster: raster))
        try await wait { viewer.pendingAsset == nil }
        guard case let .presented(new, .raster(reloaded)) = viewer.state else {
            Issue.record("Reload must complete")
            return
        }
        #expect(old.presentationSessionID != new.presentationSessionID)
        #expect(raster.frame.image !== reloaded.frame.image)
        #expect(viewer.inFlightImageRequest == nil)
        #expect(viewer.renderMaxPixelSize < 4096)
    }

    private func canvas(in view: NSView) -> ImageCanvasScrollView? {
        if let scroll = view as? ImageCanvasScrollView { return scroll }
        for child in view.subviews {
            if let scroll = canvas(in: child) { return scroll }
        }
        return nil
    }

    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition())
    }

    private func write(_ url: URL, type: UTType, size: (Int, Int), count: Int) throws {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            data, type.identifier as CFString, count, nil
        ))
        for frame in 0 ..< count {
            let context = try #require(CGContext(
                data: nil, width: size.0, height: size.1, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ))
            context.setFillColor(red: 0.6, green: 0.2, blue: CGFloat(frame) / CGFloat(count), alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: size.0, height: size.1))
            let properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.0]]
            let image = try #require(context.makeImage())
            CGImageDestinationAddImage(destination, image, type == .gif ? properties as CFDictionary : nil)
        }
        try #require(CGImageDestinationFinalize(destination))
        try (data as Data).write(to: url, options: .atomic)
    }
}
