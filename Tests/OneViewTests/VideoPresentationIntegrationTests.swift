import AppKit
import Foundation
@testable import OneView
import Testing

struct VideoPresentationIntegrationTests {
    @MainActor
    @Test func pendingVideoWaitsForOneExactPlayerLayerFrame() async throws {
        let url = try #require(
            Bundle.module.url(
                forResource: "video-playback",
                withExtension: "mov",
                subdirectory: "Fixtures"
            )
        )
        let playback = try await VideoPlaybackController.load(url)
        let host = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 640, height: 480)
        )
        let window = NSWindow(
            contentRect: host.bounds,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            playback.invalidate()
            window.orderOut(nil)
        }

        host.mount(.video(playback))
        try await playback.prepare()

        #expect(playback.canvasView.hasDrawableFrame)
        #expect(host.subviews.count == 1)
        #expect(host.subviews.first === playback.canvasView)
    }

    @MainActor
    @Test func invalidatingPendingVideoClosesItsNativeSurface() async throws {
        let url = try #require(
            Bundle.module.url(
                forResource: "video-playback",
                withExtension: "mov",
                subdirectory: "Fixtures"
            )
        )
        let playback = try await VideoPlaybackController.load(url)
        let host = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 640, height: 480)
        )
        host.mount(.video(playback))

        playback.invalidate()

        #expect(playback.canvasView.superview == nil)
        #expect(playback.canvasView.player == nil)
    }
}
