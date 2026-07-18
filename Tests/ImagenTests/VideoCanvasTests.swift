import AppKit
import AVFoundation
@testable import Imagen
import Testing

struct VideoCanvasTests {
    @MainActor
    @Test func singleClickIsOwnedByTheVideoSurface() throws {
        let surface = VideoSurfaceView()
        var clickCount = 0
        surface.singleClick = { clickCount += 1 }

        try surface.mouseUp(with: #require(mouseEvent(type: .leftMouseUp)))

        #expect(clickCount == 1)
    }

    @MainActor
    @Test func horizontalGestureNavigatesFromTheVideoSurface() throws {
        let surface = VideoSurfaceView()
        surface.player = AVPlayer()
        var directions: [NavigationDirection] = []
        surface.navigateHorizontally = { directions.append($0) }

        try surface.scrollWheel(with: #require(horizontalScrollEvent(delta: 1)))

        #expect(directions == [.next])
    }

    @MainActor
    @Test func copyPutsTheVideoFileOnThePasteboard() {
        let surface = VideoSurfaceView()
        let url = URL(fileURLWithPath: "/tmp/imagen-copy-video.mov")
        surface.player = AVPlayer(playerItem: AVPlayerItem(asset: AVURLAsset(url: url)))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("imagen-video-copy-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        surface.copyContent(to: pasteboard)

        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [:]) as? [URL]
        #expect(urls == [url])
    }

    private func horizontalScrollEvent(delta: Int32) -> NSEvent? {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .line,
            wheelCount: 2,
            wheel1: 0,
            wheel2: delta,
            wheel3: 0
        ) else { return nil }
        return NSEvent(cgEvent: event)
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
