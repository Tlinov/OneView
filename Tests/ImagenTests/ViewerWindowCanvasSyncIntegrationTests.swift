import AppKit
import Combine
import CoreGraphics
import Foundation
@testable import Imagen
import Testing

@Suite(.serialized)
struct ViewerWindowCanvasSyncIntegrationTests {
    @MainActor
    @Test func navigationNeverFitsTheWindowAroundTheOutgoingCanvas() async throws {
        let fixture = try WindowCanvasNavigationFixture()
        defer { fixture.remove() }
        let viewer = ViewerModel(
            pipeline: ImagePipeline(decoders: [WindowCanvasTransitionDecoder(fixture: fixture)])
        )
        let delegate = ImagenApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))
        delegate.application(application, open: [fixture.firstURL])
        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )
        let window = try #require(application.windows.first {
            !existingWindows.contains(ObjectIdentifier($0))
        })
        defer {
            window.orderOut(nil)
            window.close()
        }
        try await waitUntil {
            viewer.readyAssetID == fixture.firstURL
                && viewer.catalog.count == 2
                && findImageView(in: window.contentView)?.assetURL == fixture.firstURL
        }

        let firstFrame = window.frame
        var fittedAroundOutgoingCanvas = false
        let observation = viewer.$state.sink { state in
            guard case let .ready(asset, _) = state, asset.id == fixture.secondURL,
                  findImageView(in: window.contentView)?.assetURL == fixture.firstURL
            else { return }
            fittedAroundOutgoingCanvas = window.frame != firstFrame
        }
        defer { observation.cancel() }

        viewer.showNext()
        try await waitUntil {
            viewer.readyAssetID == fixture.secondURL
                && findImageView(in: window.contentView)?.assetURL == fixture.secondURL
        }

        #expect(!fittedAroundOutgoingCanvas)
        try expectCanvasMatchesWindow(window)
    }

    @MainActor
    private func expectCanvasMatchesWindow(_ window: NSWindow) throws {
        let imageView = try #require(findImageView(in: window.contentView))
        let canvas = try #require(imageView.enclosingScrollView as? ImageCanvasScrollView)
        let renderedSize = CGSize(
            width: canvas.imagePointSize.width * canvas.magnification,
            height: canvas.imagePointSize.height * canvas.magnification
        )
        #expect(renderedSize.width <= canvas.contentSize.width + 1)
        #expect(renderedSize.height <= canvas.contentSize.height + 1)
        #expect(
            abs(renderedSize.width - canvas.contentSize.width) < 1
                || abs(renderedSize.height - canvas.contentSize.height) < 1
        )
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(5),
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

@MainActor
private func findImageView(in view: NSView?) -> CanvasImageView? {
    guard let view else { return nil }
    if let imageView = view as? CanvasImageView { return imageView }
    return view.subviews.lazy.compactMap { findImageView(in: $0) }.first
}

private extension ViewerModel {
    var readyAssetID: URL? {
        guard case let .ready(asset, _) = state else { return nil }
        return asset.id
    }
}

private struct WindowCanvasNavigationFixture {
    let directory: URL
    let firstURL: URL
    let secondURL: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-window-canvas-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        firstURL = directory.appendingPathComponent("01.png")
        secondURL = directory.appendingPathComponent("02.png")
        FileManager.default.createFile(atPath: firstURL.path, contents: Data())
        FileManager.default.createFile(atPath: secondURL.path, contents: Data())
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private struct WindowCanvasTransitionDecoder: ImageDecoder {
    let fixture: WindowCanvasNavigationFixture

    func decode(_ url: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> DecodedImage {
        let size: CGSize
        switch url {
        case fixture.firstURL: size = CGSize(width: 600, height: 400)
        case fixture.secondURL: size = CGSize(width: 1800, height: 160)
        default: throw ImageDecodingError.unsupported
        }
        let context = CGContext(
            data: nil,
            width: 2,
            height: 2,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return DecodedImage(
            image: context.makeImage()!,
            sourceGeometry: .points(size),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 1,
            frameDuration: nil
        )
    }
}
