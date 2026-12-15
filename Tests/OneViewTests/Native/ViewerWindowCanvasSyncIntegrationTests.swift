import AppKit
import Combine
import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

@Suite(.serialized, .requiresDesktop)
struct ViewerWindowCanvasSyncIntegrationTests {
    @MainActor
    @Test func navigationNeverFitsTheWindowAroundTheOutgoingCanvas() async throws {
        let fixture = try WindowCanvasNavigationFixture()
        defer { fixture.remove() }
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: WindowCanvasTransitionDecoder(fixture: fixture)),

            presentationResolver: presentationResolverFixture(.raster)
        )
        let delegate = OneViewApplicationDelegate(viewer: viewer)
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
                && viewer.catalog.count == 3
                && findImageView(in: window.contentView)?.assetURL == fixture.firstURL
        }
        NativeTestApplication.order(window)
        try await waitUntil { window.isVisible }

        let firstFrame = window.frame
        var fittedAroundOutgoingCanvas = false
        let observation = viewer.$state.sink { state in
            guard case let .presented(asset, .raster(_)) = state, asset.id == fixture.secondURL,
                  findImageView(in: window.contentView)?.assetURL == fixture.firstURL
            else { return }
            fittedAroundOutgoingCanvas = window.frame != firstFrame
        }
        defer { observation.cancel() }

        let coverage = WindowTargetCoverageProbe(window: window)
        coverage.start()
        defer { coverage.cancel() }
        await Task.yield()
        let expectsAnimatedTarget = window.screen != nil
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        viewer.showNext()
        try await waitUntil {
            viewer.readyAssetID == fixture.secondURL
                && findImageView(in: window.contentView)?.assetURL == fixture.secondURL
        }

        #expect(!fittedAroundOutgoingCanvas)
        if expectsAnimatedTarget {
            try await waitUntil { coverage.sawCoveredTarget }
            #expect(coverage.sawActiveTarget)
        }
        coverage.cancel()
        try await waitUntil { canvasMatchesWindow(window) }
        try expectCanvasMatchesWindow(window)
    }

    @MainActor
    @Test func rapidShapeChangesKeepOneCanvasAndFinishAtTheLatestImage() async throws {
        let fixture = try WindowCanvasNavigationFixture()
        defer { fixture.remove() }
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: WindowCanvasTransitionDecoder(fixture: fixture)),

            presentationResolver: presentationResolverFixture(.raster)
        )
        let delegate = OneViewApplicationDelegate(viewer: viewer)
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
                && viewer.catalog.count == 3
                && findImageViews(in: window.contentView).count == 1
        }
        NativeTestApplication.order(window)
        try await waitUntil { window.isVisible }

        let coverage = WindowTargetCoverageProbe(window: window)
        coverage.start()
        defer { coverage.cancel() }
        await Task.yield()
        let expectsAnimatedTarget = window.screen != nil
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        viewer.showNext()
        try await waitUntil {
            viewer.readyAssetID == fixture.secondURL
                && findImageView(in: window.contentView)?.assetURL == fixture.secondURL
                && findImageViews(in: window.contentView).count == 1
        }
        if expectsAnimatedTarget {
            try await waitUntil { coverage.sawCoveredTarget }
            #expect(coverage.sawActiveTarget)
        }
        coverage.cancel()
        viewer.showNext()
        try await waitUntil {
            viewer.readyAssetID == fixture.thirdURL
                && findImageView(in: window.contentView)?.assetURL == fixture.thirdURL
                && findImageViews(in: window.contentView).count == 1
        }
        try await waitUntil { canvasMatchesWindow(window) }

        #expect(viewer.readyAssetID == fixture.thirdURL)
        #expect(findImageViews(in: window.contentView).count == 1)
        try expectCanvasMatchesWindow(window)
    }

    @MainActor
    private func expectCanvasMatchesWindow(_ window: NSWindow) throws {
        let imageView = try #require(findImageView(in: window.contentView))
        let canvas = try #require(imageView.enclosingScrollView as? ImageCanvasScrollView)
        #expect(canvas.windowTarget == nil)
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
    private func canvasMatchesWindow(_ window: NSWindow) -> Bool {
        guard let imageView = findImageView(in: window.contentView),
              let canvas = imageView.enclosingScrollView as? ImageCanvasScrollView,
              canvas.windowTarget == nil
        else { return false }
        let renderedSize = CGSize(
            width: canvas.imagePointSize.width * canvas.magnification,
            height: canvas.imagePointSize.height * canvas.magnification
        )
        return renderedSize.width <= canvas.contentSize.width + 1
            && renderedSize.height <= canvas.contentSize.height + 1
            && (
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
private final class WindowTargetCoverageProbe {
    private let window: NSWindow
    private var task: Task<Void, Never>?

    private(set) var sawActiveTarget = false
    private(set) var sawCoveredTarget = false

    init(window: NSWindow) {
        self.window = window
    }

    func start() {
        precondition(task == nil)
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self {
                sample()
                try? await Task.sleep(for: ViewerWindowFitScheduler.displayTurnDelay)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    private func sample() {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let imageView = findImageView(in: window.contentView),
              let canvas = imageView.enclosingScrollView as? ImageCanvasScrollView,
              canvas.windowTarget != nil
        else { return }
        sawActiveTarget = true
        guard imageView.layer?.contentsGravity == .resize else { return }
        let renderedSize = CGSize(
            width: imageView.frame.width * canvas.magnification,
            height: imageView.frame.height * canvas.magnification
        )
        let fillsViewport = abs(renderedSize.width - canvas.contentSize.width) < 1
            && abs(renderedSize.height - canvas.contentSize.height) < 1
        if fillsViewport {
            sawCoveredTarget = true
        }
    }
}

@MainActor
private func findImageView(in view: NSView?) -> CanvasImageView? {
    guard let view else { return nil }
    if let imageView = view as? CanvasImageView { return imageView }
    return view.subviews.lazy.compactMap { findImageView(in: $0) }.first
}

@MainActor
private func findImageViews(in view: NSView?) -> [CanvasImageView] {
    guard let view else { return [] }
    return (view as? CanvasImageView).map { [$0] }
        ?? view.subviews.flatMap(findImageViews)
}

private extension ViewerModel {
    var readyAssetID: URL? {
        guard case let .presented(asset, .raster(_)) = state else { return nil }
        return asset.id
    }
}

private struct WindowCanvasNavigationFixture {
    let directory: URL
    let firstURL: URL
    let secondURL: URL
    let thirdURL: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-window-canvas-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        firstURL = directory.appendingPathComponent("01.png")
        secondURL = directory.appendingPathComponent("02.png")
        thirdURL = directory.appendingPathComponent("03.png")
        FileManager.default.createFile(atPath: firstURL.path, contents: Data())
        FileManager.default.createFile(atPath: secondURL.path, contents: Data())
        FileManager.default.createFile(atPath: thirdURL.path, contents: Data())
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private struct WindowCanvasTransitionDecoder: RasterDecoder {
    let fixture: WindowCanvasNavigationFixture

    func decode(_ url: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> RasterDecode {
        let size: CGSize
        switch url {
        case fixture.firstURL: size = CGSize(width: 1200, height: 500)
        case fixture.secondURL: size = CGSize(width: 480, height: 1200)
        case fixture.thirdURL: size = CGSize(width: 800, height: 800)
        default: throw PresentationPreparationError.unsupported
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
        return RasterDecode(
            image: context.makeImage()!,
            sourceGeometry: .points(size),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 1,
            frameDuration: nil,
            temporalModel: .still
        )
    }
}
