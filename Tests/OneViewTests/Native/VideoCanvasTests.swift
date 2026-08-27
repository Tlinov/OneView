import AppKit
@preconcurrency import AVFoundation
@preconcurrency import AVKit
@testable import OneView
@testable import OneViewApplication
import SwiftUI
import Testing

struct VideoCanvasTests {
    @MainActor
    @Test func videoSurfaceOwnsTheSystemFloatingPlaybackControls() {
        let surface = VideoSurfaceView()
        let nativePlayerView: AVPlayerView = surface

        #expect(nativePlayerView.controlsStyle == .floating)
        #expect(!nativePlayerView.showsSharingServiceButton)
        #expect(!nativePlayerView.showsFullScreenToggleButton)
        #expect(!nativePlayerView.allowsPictureInPicturePlayback)
        #expect(!nativePlayerView.allowsVideoFrameAnalysis)
        #expect(nativePlayerView.speeds.isEmpty)
    }

    @MainActor
    @Test func singleClickIsOwnedByTheVideoSurface() throws {
        let surface = VideoSurfaceView()
        var clickCount = 0
        surface.singleClick = { clickCount += 1 }

        try surface.mouseUp(with: #require(mouseEvent(type: .leftMouseUp)))

        #expect(clickCount == 1)
    }

    // Жест горизонтальной навигации принадлежит единой
    // HorizontalMediaNavigationSurface (контракт — в тестах плейсхолдера);
    // видео-поверхность больше не несёт собственной копии.

    @MainActor
    @Test func copyPutsTheVideoFileOnThePasteboard() {
        let surface = VideoSurfaceView()
        let url = URL(fileURLWithPath: "/tmp/oneview-copy-video.mov")
        surface.representedURL = url
        let pasteboard = RecordingVideoPasteboard()

        surface.copyContent(to: pasteboard)

        #expect(pasteboard.clearCount == 1)
        #expect(pasteboard.urls == [url])
    }

    @MainActor
    @Test func mainVideoCanvasPublishesTheVisibleAssetName() {
        let surface = VideoSurfaceView()
        let hosting = NSHostingController(rootView: VideoCanvas(
            surface: surface,
            accessibilityName: "main-video.mov",
            singleClick: {}
        ))
        hosting.view.frame = CGRect(x: 0, y: 0, width: 640, height: 360)
        hosting.view.layoutSubtreeIfNeeded()

        #expect(surface.accessibilityRole() == .group)
        #expect(surface.accessibilityLabel() == "main-video.mov")
    }

    @MainActor
    @Test func embeddedVideoRendererPublishesTheVisibleAssetName() {
        let url = URL(fileURLWithPath: "/tmp/embedded-video.mov")
        let source = VideoPreparedSource(
            url: url,
            asset: AVURLAsset(url: url),
            sourceFingerprint: "fixture",
            pixelSize: CGSize(width: 640, height: 360),
            duration: 1
        )
        let playback = VideoPlaybackController.load(source) { _, _ in }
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

        #expect(playback.canvasView.accessibilityRole() == .group)
        #expect(playback.canvasView.accessibilityLabel() == "embedded-video.mov")
    }

    private func mouseEvent(type: NSEvent.EventType) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 0
        )
    }
}

private final class RecordingVideoPasteboard: OneViewPasteboardWriting {
    private(set) var clearCount = 0
    private(set) var urls: [URL] = []

    func clearContents() -> Int {
        clearCount += 1
        return clearCount
    }

    func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool {
        urls = objects.compactMap { ($0 as? NSURL).map { $0 as URL } }
        return true
    }

    func setData(_: Data?, forType _: NSPasteboard.PasteboardType) -> Bool {
        true
    }

    func setString(_: String, forType _: NSPasteboard.PasteboardType) -> Bool {
        true
    }
}
