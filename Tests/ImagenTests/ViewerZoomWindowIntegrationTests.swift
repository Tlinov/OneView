import AppKit
import CoreGraphics
import Foundation
@testable import Imagen
import SwiftUI
import Testing

struct ViewerZoomWindowIntegrationTests {
    @MainActor
    @Test func aZoomCommandIsNotReplayedWhenNavigationCreatesTheNextCanvas() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-zoom-navigation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = directory.appendingPathComponent("01.png")
        let secondURL = directory.appendingPathComponent("02.png")
        FileManager.default.createFile(atPath: firstURL.path, contents: Data())
        FileManager.default.createFile(atPath: secondURL.path, contents: Data())

        let viewer = ViewerModel(pipeline: ImagePipeline(decoders: [ZoomNavigationDecoder()]))
        let controls = ViewerControls()
        viewer.open(firstURL)
        try await waitUntil { viewer.zoomTestAssetID == firstURL && viewer.catalog.count == 2 }

        let rootView = ViewerScreen(
            viewer: viewer,
            controls: controls,
            resizeWindow: { _ in false },
            didAppear: {}
        )
        .environmentObject(viewer)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 420, height: 320),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = NSHostingController(rootView: rootView)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        let firstCanvas = try await waitForCanvas(in: #require(window.contentView))
        let fittedMagnification = ImageDisplayGeometry.fittedMagnification(
            imageSize: firstCanvas.imagePointSize,
            viewport: firstCanvas.contentSize
        )
        controls.perform(.zoomIn)
        try await waitUntil { firstCanvas.magnification > fittedMagnification + 0.01 }

        viewer.showNext()
        try await waitUntil { viewer.zoomTestAssetID == secondURL }
        let secondCanvas = try await waitForCanvas(
            in: #require(window.contentView),
            excluding: firstCanvas
        )
        try await Task.sleep(for: .milliseconds(30))
        let secondFittedMagnification = ImageDisplayGeometry.fittedMagnification(
            imageSize: secondCanvas.imagePointSize,
            viewport: secondCanvas.contentSize
        )

        #expect(abs(secondCanvas.magnification - secondFittedMagnification) < 0.001)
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

        let sizer = ViewerWindowSizer()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )
        sizer.fit(
            window: window,
            presentationID: .asset(URL(fileURLWithPath: "/tmp/portrait.png")),
            sourceGeometry: .pixels(imageSize),
            display: display
        )
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()
        let fittedFrame = window.frame
        scrollView.resizeWindow = { factor in
            sizer.zoom(window: window, factor: factor, display: display)
        }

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
    private func waitForCanvas(
        in view: NSView,
        excluding excludedCanvas: ImageCanvasScrollView? = nil,
        timeout: Duration = .seconds(2)
    ) async throws -> ImageCanvasScrollView {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            view.layoutSubtreeIfNeeded()
            let matchingCanvas = findCanvas(in: view)
            let isDifferentCanvas = matchingCanvas !== excludedCanvas
            let hasImagePointSize = matchingCanvas?.imagePointSize != .zero
            if isDifferentCanvas, hasImagePointSize {
                return try #require(matchingCanvas)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        return try #require(findCanvas(in: view))
    }

    @MainActor
    private func findCanvas(in view: NSView) -> ImageCanvasScrollView? {
        if let canvas = view as? ImageCanvasScrollView { return canvas }
        return view.subviews.lazy.compactMap(findCanvas).first
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(2),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
    }
}

private extension ViewerModel {
    var zoomTestAssetID: URL? {
        guard case let .ready(asset, _) = state else { return nil }
        return asset.id
    }
}

private struct ZoomNavigationDecoder: ImageDecoder {
    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> DecodedImage {
        let context = CGContext(
            data: nil,
            width: 800,
            height: 400,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return DecodedImage(
            image: context.makeImage()!,
            sourceGeometry: .points(CGSize(width: 800, height: 400)),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 1,
            frameDuration: nil
        )
    }
}
