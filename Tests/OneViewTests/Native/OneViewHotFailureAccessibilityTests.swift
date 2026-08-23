import AppKit
import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

@Suite(.serialized)
@MainActor
struct OneViewHotFailureAccessibilityTests {
    @Test func replacementFailureKeepsTheCommittedSurfaceAndPublishesEvidence() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-hot-failure-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let committedURL = directory.appendingPathComponent("committed.png")
        let failingURL = directory.appendingPathComponent("replacement.png")
        try Data("committed".utf8).write(to: committedURL)
        try Data("failure".utf8).write(to: failingURL)

        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: HotFailureRasterDecoder(failingURL: failingURL)),
            presentationResolver: presentationResolverFixture(.raster)
        )
        let delegate = OneViewApplicationDelegate(viewer: viewer)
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

        delegate.application(application, open: [committedURL])
        try await waitUntil {
            window.contentView?.layoutSubtreeIfNeeded()
            guard case let .presented(asset, .raster) = viewer.state,
                  let imageView = findImageView(in: window.contentView)
            else { return false }
            return asset.url == committedURL
                && imageView.assetURL == committedURL
                && imageView.layer?.contents != nil
        }
        delegate.application(application, open: [failingURL])
        try await waitUntil {
            guard case let .presented(asset, .raster) = viewer.state else { return false }
            return asset.url == committedURL
                && viewer.pendingAsset == nil
                && viewer.replacementFailure?.asset.url == failingURL
        }

        let evidence = try #require(OneViewRuntimeVerification.accessibilityElement(
            identifier: "viewer.hotReplacementFailure",
            in: window
        ))
        #expect(evidence.treeValues.contains(failingURL.lastPathComponent))
        #expect(evidence.treeValues.contains(
            PresentationPreparationError.unsupported.localizedDescription
        ))
        #expect(findImageView(in: window.contentView)?.assetURL == committedURL)
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
    }

    private func findImageView(in view: NSView?) -> CanvasImageView? {
        guard let view else { return nil }
        if let imageView = view as? CanvasImageView { return imageView }
        return view.subviews.lazy.compactMap(findImageView).first
    }
}

private struct HotFailureRasterDecoder: RasterDecoder {
    let failingURL: URL

    func decode(_ url: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> RasterDecode {
        guard url.standardizedFileURL != failingURL.standardizedFileURL else {
            throw PresentationPreparationError.unsupported
        }
        guard let context = CGContext(
            data: nil,
            width: 640,
            height: 360,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let image = context.makeImage() else {
            throw PresentationPreparationError.renderingFailed
        }
        return RasterDecode(
            image: image,
            sourceGeometry: .points(CGSize(width: 640, height: 360)),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 1,
            frameDuration: nil,
            temporalModel: .still
        )
    }
}
