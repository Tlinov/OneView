import AppKit
import AVFoundation
@testable import Imagen
import Testing

struct VideoCanvasTests {
    @MainActor
    @Test func horizontalGestureNavigatesFromTheVideoSurface() throws {
        let surface = VideoSurfaceView()
        surface.player = AVPlayer()
        var directions: [HorizontalNavigationDirection] = []
        surface.navigateHorizontally = { directions.append($0) }

        try surface.scrollWheel(with: #require(horizontalScrollEvent(delta: 1)))

        #expect(directions == [.next])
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
}
