import AppKit
import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

@Suite(.serialized)
struct OneViewApplicationLaunchIntegrationTests {
    @MainActor
    @Test func coldOpenCommitsTheFileBeforeTheFirstVisibleFrame() async throws {
        let url = URL(fileURLWithPath: "/tmp/oneview-cold-open.png")
        let gate = LaunchDecodeGate()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ControlledLaunchRasterDecoder(gate: gate)),

            presentationResolver: presentationResolverFixture(.raster)
        )
        let delegate = OneViewApplicationDelegate(viewer: viewer)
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

        #expect(viewer.isEmptyForLaunchTest)
        #expect(viewer.pendingAssetURLForLaunchTest == url)
        #expect(viewer.coldPendingAsset?.url == url)
        #expect(window.title == url.lastPathComponent)
        await gate.waitUntilStarted()
        #expect(!window.isVisible)
        let loadingEvidence = try #require(OneViewRuntimeVerification.accessibilityElement(
            identifier: "viewer.coldLoading",
            in: window
        ))
        #expect(loadingEvidence.treeValues.contains(OneViewL10n.string(
            "viewer.loading",
            url.lastPathComponent
        )))

        await gate.release()
        try await expectHostedImage(viewer: viewer, window: window)
        #expect(window.isVisible)
    }

    @MainActor
    @Test func firstOpenAfterAnEmptyLaunchTracksThePendingTarget() async throws {
        let url = URL(fileURLWithPath: "/tmp/oneview-first-running-open.png")
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: LaunchRasterDecoder()),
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
        #expect(viewer.isEmptyForLaunchTest)

        delegate.application(application, open: [url])

        #expect(viewer.isEmptyForLaunchTest)
        #expect(viewer.pendingAssetURLForLaunchTest == url)
        #expect(window.title == url.lastPathComponent)
        try await expectHostedImage(viewer: viewer, window: window)
    }

    @MainActor
    @Test func firstOpenKeepsTheCommittedEmptySurfaceUntilMediaIsReady() async throws {
        let url = URL(fileURLWithPath: "/tmp/oneview-first-running-open-blocked.png")
        let gate = LaunchDecodeGate()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ControlledLaunchRasterDecoder(gate: gate)),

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
        #expect(window.isVisible)
        #expect(viewer.isEmptyForLaunchTest)

        delegate.application(application, open: [url])
        await gate.waitUntilStarted()

        #expect(viewer.isEmptyForLaunchTest)

        await gate.release()
        try await expectHostedImage(viewer: viewer, window: window)
    }

    @MainActor
    @Test func firstFileReopensAHiddenWindowOnlyAfterItsContentIsReady() async throws {
        let url = URL(fileURLWithPath: "/tmp/oneview-hidden-first-open.png")
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: LaunchRasterDecoder()),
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
        window.orderOut(nil)
        #expect(!window.isVisible)

        delegate.application(application, open: [url])

        #expect(viewer.isEmptyForLaunchTest)
        #expect(viewer.pendingAssetURLForLaunchTest == url)
        #expect(!window.isVisible)
        try await expectHostedImage(viewer: viewer, window: window)
        #expect(window.isVisible)
    }

    @MainActor
    @Test func hiddenWindowWaitsForTheExactNewAssetInsteadOfPresentingTheOldCommit() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-hidden-replacement-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = directory.appendingPathComponent("01.png")
        let secondURL = directory.appendingPathComponent("02.png")
        try Data().write(to: firstURL)
        try Data().write(to: secondURL)
        let gate = LaunchDecodeGate()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: SelectivelyControlledLaunchRasterDecoder(
                blockedURL: secondURL,
                gate: gate
            )),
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
        delegate.application(application, open: [firstURL])
        try await waitUntil {
            viewer.readyAssetURLForLaunchTest == firstURL && window.isVisible
        }

        window.orderOut(nil)
        delegate.application(application, open: [secondURL])
        await gate.waitUntilStarted()

        #expect(viewer.readyAssetURLForLaunchTest == firstURL)
        #expect(viewer.coldPendingAsset == nil)
        #expect(!window.isVisible)

        await gate.release()
        try await waitUntil {
            window.contentView?.layoutSubtreeIfNeeded()
            guard let imageView = findLaunchImageView(in: window.contentView) else { return false }
            return viewer.readyAssetURLForLaunchTest == secondURL
                && viewer.pendingCandidate == nil
                && imageView.assetURL == secondURL
                && imageView.window === window
                && imageView.displayedImage != nil
                && imageView.layer?.contents != nil
                && window.isVisible
        }
    }

    @MainActor
    @Test func hiddenWindowWaitsForAReloadOfTheSameChangedFile() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-hidden-reload-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([1]).write(to: url)
        let gate = LaunchDecodeGate()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ReloadControlledLaunchRasterDecoder(gate: gate)),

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
        delegate.application(application, open: [url])
        try await waitUntil {
            viewer.readyAssetURLForLaunchTest == url && window.isVisible
        }

        window.orderOut(nil)
        try Data([1, 2]).write(to: url)
        delegate.application(application, open: [url])
        await gate.waitUntilStarted()

        #expect(!window.isVisible)

        await gate.release()
        try await waitUntil {
            viewer.readyAssetURLForLaunchTest == url
                && viewer.pendingAssetURLForLaunchTest == nil
                && window.isVisible
        }
    }

    @MainActor
    @Test func coldOpenOfARealSVGCommitsAMountedCanvasInsteadOfAQuickLookFailure() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-cold-open-\(UUID().uuidString).svg")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg"
                 width="900" height="600" viewBox="0 0 900 600">
              <rect width="900" height="600" fill="#ff375f"/>
              <path d="M 80 300 L 820 300" stroke="#ffffff" stroke-width="24"/>
            </svg>
            """.utf8
        ).write(to: url)

        let viewer = ViewerModel()
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))

        delegate.application(application, open: [url])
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
            window.contentView?.layoutSubtreeIfNeeded()
            return viewer.svgAssetURLForLaunchTest == url
                && findLaunchSVGCanvas(in: window.contentView)?.window === window
                && window.isVisible
        }
        if viewer.svgPresentationForLaunchTest == nil {
            Issue.record("SVG presentation did not commit: \(viewer.launchStateDescription)")
        }
        let presentation = try #require(viewer.svgPresentationForLaunchTest)
        #expect(try await presentation.runtimeState().ready)
        #expect(presentation.source.sourceGeometry == .points(CGSize(width: 900, height: 600)))
    }

    @MainActor
    @Test func coldFailurePresentsACompactReadableResultInsteadOfLeavingTheAppHidden() async throws {
        let url = URL(fileURLWithPath: "/tmp/oneview-cold-failure.unsupported")
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: FailingLaunchRasterDecoder()),

            presentationResolver: presentationResolverFixture(.raster)
        )
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))

        delegate.application(application, open: [url])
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
            viewer.failedAssetURLForLaunchTest == url && window.isVisible
        }
        let failureEvidence = try #require(OneViewRuntimeVerification.accessibilityElement(
            identifier: "viewer.coldFailure",
            in: window
        ))
        #expect(failureEvidence.treeValues.contains(url.lastPathComponent))
        #expect(failureEvidence.treeValues.contains(
            PresentationPreparationError.unsupported.localizedDescription
        ))
        #expect(
            window.contentRect(forFrameRect: window.frame).size
                == ViewerPresentationGeometryController.emptyContentSize
        )
    }
}

extension OneViewApplicationLaunchIntegrationTests {
    @MainActor
    private func expectHostedImage(viewer: ViewerModel, window: NSWindow) async throws {
        try await waitUntil {
            window.contentView?.layoutSubtreeIfNeeded()
            guard viewer.isReadyForLaunchTest,
                  let imageView = findLaunchImageView(in: window.contentView)
            else { return false }
            return window.isVisible
                && imageView.displayedImage != nil
                && imageView.layer?.contents != nil
                && imageView.frame.width > 0
                && imageView.frame.height > 0
        }
        let imageView = try #require(findLaunchImageView(in: window.contentView))
        #expect(imageView.accessibilityIdentifier() == "viewer.presentation.raster")
    }

    @MainActor
    func waitUntil(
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
private func findLaunchImageView(in view: NSView?) -> CanvasImageView? {
    guard let view else { return nil }
    if let imageView = view as? CanvasImageView { return imageView }
    return view.subviews.lazy.compactMap { findLaunchImageView(in: $0) }.first
}

@MainActor
private func findLaunchSVGCanvas(in view: NSView?) -> SVGCanvasView? {
    guard let view else { return nil }
    if let canvas = view as? SVGCanvasView { return canvas }
    return view.subviews.lazy.compactMap { findLaunchSVGCanvas(in: $0) }.first
}

@MainActor
func findLaunchTextWebView(in view: NSView?) -> TextDocumentWebView? {
    guard let view else { return nil }
    if let webView = view as? TextDocumentWebView { return webView }
    return view.subviews.lazy.compactMap { findLaunchTextWebView(in: $0) }.first
}

private extension ViewerModel {
    var isEmptyForLaunchTest: Bool {
        if case .empty = state { return true }
        return false
    }

    var pendingAssetURLForLaunchTest: URL? {
        pendingAsset?.url
    }

    var isReadyForLaunchTest: Bool {
        if case .presented(_, .raster) = state { return true }
        return false
    }

    var readyAssetURLForLaunchTest: URL? {
        guard case let .presented(asset, .raster(_)) = state else { return nil }
        return asset.url
    }

    var readyFormatForLaunchTest: String? {
        guard case let .presented(_, .raster(raster)) = state else { return nil }
        return raster.container.formatName
    }

    var svgAssetURLForLaunchTest: URL? {
        guard case let .presented(asset, .svg) = state else { return nil }
        return asset.url
    }

    var svgPresentationForLaunchTest: SVGPresentationController? {
        guard case let .presented(_, .svg(presentation)) = state else { return nil }
        return presentation
    }

    var launchStateDescription: String {
        switch state {
        case .empty:
            "empty; pending=\(pendingAsset?.url.path ?? "none")"
        case let .presented(asset, presentation):
            "presented \(asset.url.path); capabilities=\(presentation.capabilities)"
        case let .failed(asset, message):
            "failed \(asset.url.path): \(message)"
        }
    }

    var failedAssetURLForLaunchTest: URL? {
        guard case let .failed(asset, _) = state else { return nil }
        return asset.url
    }
}

private struct LaunchRasterDecoder: RasterDecoder {
    func decode(_: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> RasterDecode {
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
        return RasterDecode(
            image: context.makeImage()!,
            sourceGeometry: .pixels(CGSize(width: 840, height: 420)),
            formatName: "TEST",
            frameIndex: frameIndex,
            frameCount: 1,
            frameDuration: nil,
            temporalModel: .still
        )
    }
}

private actor LaunchDecodeGate {
    private var isStarted = false
    private var isReleased = false
    private var startContinuations: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuations: [CheckedContinuation<Void, Never>] = []

    func waitUntilStarted() async {
        guard !isStarted else { return }
        await withCheckedContinuation { continuation in
            startContinuations.append(continuation)
        }
    }

    func waitUntilReleased() async {
        isStarted = true
        startContinuations.forEach { $0.resume() }
        startContinuations.removeAll()
        guard !isReleased else { return }
        await withCheckedContinuation { continuation in
            releaseContinuations.append(continuation)
        }
    }

    func release() {
        isReleased = true
        releaseContinuations.forEach { $0.resume() }
        releaseContinuations.removeAll()
    }
}

private struct ControlledLaunchRasterDecoder: RasterDecoder {
    let gate: LaunchDecodeGate

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        await gate.waitUntilReleased()
        try Task.checkCancellation()
        return try await LaunchRasterDecoder().decode(
            url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        )
    }
}

private struct SelectivelyControlledLaunchRasterDecoder: RasterDecoder {
    let blockedURL: URL
    let gate: LaunchDecodeGate

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        if url.standardizedFileURL == blockedURL.standardizedFileURL {
            await gate.waitUntilReleased()
            try Task.checkCancellation()
        }
        return try await LaunchRasterDecoder().decode(
            url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        )
    }
}

private actor ReloadControlledLaunchRasterDecoder: RasterDecoder {
    let gate: LaunchDecodeGate
    private var calls = 0

    init(gate: LaunchDecodeGate) {
        self.gate = gate
    }

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        calls += 1
        if calls > 1 {
            await gate.waitUntilReleased()
            try Task.checkCancellation()
        }
        return try await LaunchRasterDecoder().decode(
            url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        )
    }
}

private struct FailingLaunchRasterDecoder: RasterDecoder {
    func decode(_: URL, frameIndex _: Int, maxPixelSize _: Int) async throws -> RasterDecode {
        throw PresentationPreparationError.unsupported
    }
}
