import AppKit
@testable import OneView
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
