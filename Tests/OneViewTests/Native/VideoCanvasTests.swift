import AppKit
@preconcurrency import AVFoundation
@preconcurrency import AVKit
@testable import OneView
@testable import OneViewApplication
import SwiftUI
import Testing

struct VideoCanvasTests {
    @MainActor
    @Test func videoFrameDelegatesRenderingToAVKitAndInputToTheMediaSurface() {
        let canvas = VideoCanvasView()
        let playerView: AVPlayerView = canvas.playbackView

        #expect(playerView.controlsStyle == .none)
        #expect(!playerView.allowsMagnification)
        #expect(!playerView.showsSharingServiceButton)
        #expect(!playerView.showsFullScreenToggleButton)
        #expect(!playerView.allowsPictureInPicturePlayback)
        #expect(!playerView.allowsVideoFrameAnalysis)
        #expect(playerView.speeds.isEmpty)
        #expect(playerView.superview === canvas)
        #expect(canvas.inputSurface.superview === canvas)
        #expect(canvas.subviews.last === canvas.inputSurface)
    }

    @MainActor
    @Test func singleClickIsOwnedByTheSharedMediaInputSurface() {
        let canvas = VideoCanvasView()
        var clickCount = 0
        canvas.singleClick = { clickCount += 1 }

        canvas.inputSurface.performClickAction(count: 1)

        #expect(clickCount == 1)
    }

    @MainActor
    @Test func videoFrameCoversTheWindowWhileItsShapeMorphs() {
        let canvas = VideoCanvasView()
        canvas.imageCanvasWindowSurfaceTransitionDidChange(.active(
            ImageCanvasWindowSurfaceTransition(
                revision: 1,
                targetViewport: CGSize(width: 900, height: 500)
            )
        ))

        #expect(canvas.playbackView.videoGravity == .resize)

        canvas.imageCanvasWindowSurfaceTransitionDidChange(.retired(revision: 2))
        #expect(canvas.playbackView.videoGravity == .resize)

        canvas.imageCanvasWindowSurfaceTransitionDidChange(.retired(revision: 1))
        #expect(canvas.playbackView.videoGravity == .resizeAspect)
    }

    @MainActor
    @Test func copyPutsTheVideoFileOnThePasteboard() {
        let canvas = VideoCanvasView()
        let url = URL(fileURLWithPath: "/tmp/oneview-copy-video.mov")
        canvas.representedURL = url
        let pasteboard = NSPasteboard(
            name: NSPasteboard.Name("oneview-copy-video-\(UUID().uuidString)")
        )
        defer { pasteboard.releaseGlobally() }

        canvas.inputSurface.copyContent(to: pasteboard)

        let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]
        #expect(urls == [url])
    }

    @MainActor
    @Test func mainVideoUsesTheSharedZoomAndNavigationViewport() async throws {
        let url = URL(fileURLWithPath: "/tmp/main-video.mov")
        let playback = makePlayback(url: url, size: CGSize(width: 640, height: 360))
        defer { playback.invalidate() }
        let canvas = ZoomableVideoCanvas(
            presentation: playback,
            presentationID: MediaPresentationID(asset: ImageAsset(url: url)),
            command: nil,
            windowScaler: .inert,
            fitWindow: { _, _ in nil },
            navigateHorizontally: { _ in },
            canNavigateHorizontally: { _ in true },
            horizontalNavigationEnabled: true,
            singleClick: {},
            accessibilityName: "main-video.mov"
        )
        let hosting = NSHostingController(rootView: canvas)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 360),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = hosting
        NativeTestApplication.order(window)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(30))
        window.contentView?.layoutSubtreeIfNeeded()

        let scrollView = try #require(window.contentView.flatMap(findScrollView))
        let expectedPointSize = ImageSourceGeometry.pixels(playback.pixelSize).naturalPointSize(
            backingScale: window.backingScaleFactor
        )
        #expect(scrollView.documentView === playback.canvasView)
        #expect(scrollView.imagePointSize == expectedPointSize)
        #expect(scrollView.contentScalingMode == .documentResize)
        #expect(abs(scrollView.magnification - 1) < 0.001)
        #expect(scrollView.allowsMagnification)
        #expect(scrollView.horizontalNavigationEnabled)
        #expect(!scrollView.verticalPageNavigationEnabled)
        #expect(playback.canvasView.accessibilityLabel() == "main-video.mov")

        let fitted = scrollView.presentationMagnification
        scrollView.changeMagnification(by: 1.25)
        #expect(scrollView.presentationMagnification > fitted)
        #expect(scrollView.allowsScrollPanning)
    }

    @MainActor
    @Test func tinyVideoFitsALargeViewportByResizingItsNativeSurface() async throws {
        let url = URL(fileURLWithPath: "/tmp/tiny-video.mov")
        let playback = makePlayback(url: url, size: CGSize(width: 64, height: 48))
        defer { playback.invalidate() }
        let canvas = ZoomableVideoCanvas(
            presentation: playback,
            presentationID: MediaPresentationID(asset: ImageAsset(url: url)),
            command: nil,
            windowScaler: .inert,
            fitWindow: { _, _ in nil },
            navigateHorizontally: { _ in },
            canNavigateHorizontally: { _ in true },
            horizontalNavigationEnabled: true,
            singleClick: {},
            accessibilityName: "tiny-video.mov"
        )
        let hosting = NSHostingController(rootView: canvas)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = hosting
        NativeTestApplication.order(window)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(30))
        window.setContentSize(CGSize(width: 2400, height: 1350))
        try await Task.sleep(for: .milliseconds(30))
        window.contentView?.layoutSubtreeIfNeeded()

        let scrollView = try #require(window.contentView.flatMap(findScrollView))
        let nativeSize = playback.canvasView.frame.size

        #expect(scrollView.contentScalingMode == .documentResize)
        #expect(scrollView.presentationMagnification > 16)
        #expect(abs(scrollView.magnification - 1) < 0.001)
        #expect(abs(
            nativeSize.width
                - scrollView.imagePointSize.width * scrollView.presentationMagnification
        ) < 0.5)
        #expect(abs(
            nativeSize.height
                - scrollView.imagePointSize.height * scrollView.presentationMagnification
        ) < 0.5)
        #expect(playback.canvasView.playbackView.frame == playback.canvasView.bounds)
        #expect(playback.canvasView.inputSurface.frame == playback.canvasView.bounds)
    }

    @MainActor
    @Test func embeddedVideoUsesTheSharedMediaViewport() throws {
        let url = URL(fileURLWithPath: "/tmp/embedded-video.mov")
        let playback = makePlayback(url: url, size: CGSize(width: 640, height: 360))
        let parent = NSViewController()
        let renderer = EmbeddedPresentationRenderer(parentController: parent)
        parent.view = renderer.view
        defer {
            renderer.clear()
            playback.invalidate()
        }

        renderer.commit(
            .video(playback),
            asset: ImageAsset(url: url),
            allowsEditing: false
        )

        let scrollView = try #require(findScrollView(in: renderer.view))
        #expect(scrollView.documentView === playback.canvasView)
        #expect(playback.canvasView.accessibilityRole() == .group)
        #expect(playback.canvasView.accessibilityLabel() == "embedded-video.mov")
    }

    @MainActor
    private func makePlayback(url: URL, size: CGSize) -> VideoPlaybackController {
        VideoPlaybackController.load(VideoPreparedSource(
            url: url,
            asset: AVURLAsset(url: url),
            sourceFingerprint: "fixture",
            pixelSize: size,
            duration: 1
        )) { _, _ in }
    }

    @MainActor
    private func findScrollView(in view: NSView) -> ImageCanvasScrollView? {
        if let scrollView = view as? ImageCanvasScrollView { return scrollView }
        return view.subviews.lazy.compactMap(findScrollView).first
    }
}
