import AppKit
import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import SwiftUI
import Testing

struct ViewerZoomWindowIntegrationTests {
    @MainActor
    @Test func aZoomCommandIsNotReplayedWhenNavigationCreatesTheNextCanvas() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-zoom-navigation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = directory.appendingPathComponent("01.png")
        let secondURL = directory.appendingPathComponent("02.png")
        FileManager.default.createFile(atPath: firstURL.path, contents: Data())
        FileManager.default.createFile(atPath: secondURL.path, contents: Data())

        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ZoomNavigationDecoder()),
            presentationResolver: presentationResolverFixture(.raster)
        )
        let controls = ViewerControls()
        viewer.open(firstURL)
        try await waitForZoomCondition { viewer.zoomTestAssetID == firstURL && viewer.catalog.count == 2 }

        let rootView = ViewerScreen(
            viewer: viewer,
            controls: controls
        )
        .environmentObject(viewer)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 420, height: 320),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.sizingOptions = []
        hostingView.frame = try #require(window.contentView).bounds
        hostingView.autoresizingMask = [.width, .height]
        window.contentView = hostingView
        NativeTestApplication.order(window)
        defer { window.orderOut(nil) }

        let firstCanvas = try await waitForZoomCanvas(in: #require(window.contentView))
        #expect(firstCanvas.contentSize == CGSize(width: 420, height: 320))
        let fittedMagnification = ImageDisplayGeometry.fittedMagnification(
            imageSize: firstCanvas.imagePointSize,
            viewport: firstCanvas.contentSize
        )
        controls.perform(.zoomIn)
        try await waitForZoomCondition { firstCanvas.magnification > fittedMagnification + 0.01 }

        viewer.showNext()
        try await waitForZoomCondition { viewer.zoomTestAssetID == secondURL }
        let secondCanvas = try await waitForZoomCanvas(
            in: #require(window.contentView),
            excluding: firstCanvas
        )
        try await waitForZoomCondition {
            let fittedMagnification = ImageDisplayGeometry.fittedMagnification(
                imageSize: secondCanvas.imagePointSize,
                viewport: secondCanvas.contentSize
            )
            return abs(secondCanvas.magnification - fittedMagnification) < 0.001
        }
    }

    @MainActor
    @Test func minimumWindowKeepsAPortraitCanvasFittedWhenZoomingOut() {
        let window = NSWindow(
            contentRect: CGRect(x: 200, y: 200, width: 800, height: 500),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let scrollView = ImageCanvasScrollView(frame: window.contentView?.bounds ?? .zero)
        let imageSize = CGSize(width: 332, height: 568)
        scrollView.documentView = NSView(frame: CGRect(origin: .zero, size: imageSize))
        scrollView.imagePointSize = imageSize
        window.contentView = scrollView

        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/portrait.png"),
            sourceGeometry: .pixels(imageSize),
            display: display
        )
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()
        let fittedFrame = window.frame
        scrollView.windowScaler = sizer.windowScaler(for: window, display: display)

        scrollView.zoom(by: 0.8)
        scrollView.layoutSubtreeIfNeeded()

        let fittedMagnification = ImageDisplayGeometry.fittedMagnification(
            imageSize: imageSize,
            viewport: scrollView.contentSize
        )
        #expect(window.frame == fittedFrame)
        #expect(abs(scrollView.magnification - fittedMagnification) < 0.001)
    }

    @MainActor
    @Test func zoomRoundTripKeepsAPortraitFullBleedWithoutWindowLag() {
        let window = NSWindow(
            contentRect: CGRect(x: 200, y: 200, width: 800, height: 500),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let scrollView = ImageCanvasScrollView(frame: window.contentView?.bounds ?? .zero)
        let imageSize = CGSize(width: 595, height: 842)
        scrollView.documentView = NSView(frame: CGRect(origin: .zero, size: imageSize))
        scrollView.imagePointSize = imageSize
        window.contentView = scrollView

        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/portrait-round-trip.png"),
            sourceGeometry: .pixels(imageSize),
            display: display
        )
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()
        let fittedFrame = window.frame
        let fittedMagnification = scrollView.magnification
        scrollView.windowScaler = sizer.windowScaler(for: window, display: display)

        for _ in 0 ..< 8 {
            scrollView.zoom(by: 1.25)
            scrollView.layoutSubtreeIfNeeded()

            #expect(window.frame.height == display.visibleFrame.height)
            #expect(window.frame.width > fittedFrame.width)
            expectZoomFullBleed(scrollView, imagePointSize: imageSize)

            scrollView.zoom(by: 0.8)
            scrollView.layoutSubtreeIfNeeded()

            #expect(zoomSizesAreClose(window.frame.size, fittedFrame.size))
            #expect(abs(scrollView.magnification - fittedMagnification) < 0.001)
            expectZoomFullBleed(scrollView, imagePointSize: imageSize)
        }
    }
}

private struct ZoomNavigationDecoder: RasterDecoder {
    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> RasterDecode {
        let context = CGContext(
            data: nil,
            width: 800,
            height: 400,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return RasterDecode(
            image: context.makeImage()!,
            sourceGeometry: .points(CGSize(width: 800, height: 400)),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 1,
            frameDuration: nil,
            temporalModel: .still
        )
    }
}
