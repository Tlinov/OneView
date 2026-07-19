import AppKit
import CoreGraphics
import Foundation
@testable import Imagen
import Testing

@Suite(.serialized)
struct ImagenApplicationLaunchIntegrationTests {
    @MainActor
    @Test func coldOpenCommitsTheFileBeforeTheFirstVisibleFrame() async throws {
        let url = URL(fileURLWithPath: "/tmp/imagen-cold-open.png")
        let viewer = ViewerModel(pipeline: ImagePipeline(decoders: [LaunchImageDecoder()]))
        let delegate = ImagenApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))

        delegate.application(application, open: [url])
        #expect(viewer.isEmptyForLaunchTest)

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

        #expect(viewer.isLoadingForLaunchTest)
        #expect(window.title == url.lastPathComponent)

        try await expectHostedImage(viewer: viewer, window: window)
    }

    @MainActor
    @Test func firstOpenAfterAnEmptyLaunchCommitsWithoutAnEmptyTurn() async throws {
        let url = URL(fileURLWithPath: "/tmp/imagen-first-running-open.png")
        let viewer = ViewerModel(pipeline: ImagePipeline(decoders: [LaunchImageDecoder()]))
        let delegate = ImagenApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))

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
        #expect(viewer.isEmptyForLaunchTest)

        delegate.application(application, open: [url])

        #expect(viewer.isLoadingForLaunchTest)
        #expect(window.title == url.lastPathComponent)
        try await expectHostedImage(viewer: viewer, window: window)
    }

    @MainActor
    private func expectHostedImage(viewer: ViewerModel, window: NSWindow) async throws {
        try await waitUntil {
            window.contentView?.layoutSubtreeIfNeeded()
            guard viewer.isReadyForLaunchTest,
                  let imageView = findLaunchImageView(in: window.contentView)
            else { return false }
            return imageView.displayedImage != nil
                && imageView.layer?.contents != nil
                && imageView.frame.width > 0
                && imageView.frame.height > 0
        }
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(1),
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
private func findLaunchImageView(in view: NSView?) -> CanvasImageView? {
    guard let view else { return nil }
    if let imageView = view as? CanvasImageView { return imageView }
    return view.subviews.lazy.compactMap { findLaunchImageView(in: $0) }.first
}

private extension ViewerModel {
    var isEmptyForLaunchTest: Bool {
        if case .empty = state { return true }
        return false
    }

    var isLoadingForLaunchTest: Bool {
        if case .loading = state { return true }
        return false
    }

    var isReadyForLaunchTest: Bool {
        if case .ready = state { return true }
        return false
    }
}

private struct LaunchImageDecoder: ImageDecoder {
    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> DecodedImage {
        let context = CGContext(
            data: nil,
            width: 840,
            height: 420,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(NSColor.systemPink.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 840, height: 420))
        return DecodedImage(
            image: context.makeImage()!,
            sourceGeometry: .pixels(CGSize(width: 840, height: 420)),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 1,
            frameDuration: nil
        )
    }
}
