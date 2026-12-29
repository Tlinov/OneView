@preconcurrency import AVFoundation
import Foundation
@testable import OneView
import Testing

struct VideoPlaybackControllerTests {
    @MainActor
    @Test func discardingAnUnreadyVideoCancelsAndDrainsItsFirstFrameProbe() async throws {
        let url = try #require(
            Bundle.module.url(forResource: "video-playback", withExtension: "mov", subdirectory: "Fixtures")
        )
        let source = try await VideoPreparedSource.load(url)
        var started = false
        var sawCancellation = false
        let playback = VideoPlaybackController.load(source) { _, timeout in
            started = true
            defer { sawCancellation = Task.isCancelled }
            try await Task.sleep(for: timeout)
            throw PresentationPreparationError.timedOut
        }
        let candidate = PresentationCandidate(
            asset: ImageAsset(url: url), presentation: .video(playback), preparation: { try await playback.prepare() }
        )
        let task = Task { try await candidate.prepare() }
        try await waitUntil { started }
        await candidate.discard()
        #expect(sawCancellation)
        #expect(candidate.presentation == nil)
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @MainActor
    @Test func loadsSeeksAndControlsANativeVideo() async throws {
        let url = try #require(
            Bundle.module.url(
                forResource: "video-playback",
                withExtension: "mov",
                subdirectory: "Fixtures"
            )
        )

        let source = try await VideoPreparedSource.load(url)
        let playback = VideoPlaybackController.load(source)

        #expect(playback.pixelSize == CGSize(width: 64, height: 48))
        #expect(playback.duration >= 0.19)
        playback.seek(to: 0.1)
        #expect(abs(playback.currentTime - 0.1) < 0.001)
        playback.toggleMuted()
        try await waitUntil { playback.isMuted }
        #expect(playback.player.isMuted)
        playback.acceptObservedTime(0.02)
        #expect(abs(playback.currentTime - 0.02) < 0.001)
        playback.acceptPlaybackEnded()
        #expect(abs(playback.currentTime - playback.duration) < 0.001)
        playback.play()
        try await waitUntil { playback.isPlaying }
        playback.acceptPlaybackInterruption()
        #expect(!playback.isPlaying)
        playback.play()
        try await waitUntil { playback.isPlaying }
        NotificationCenter.default.post(
            name: .AVPlayerItemDidPlayToEndTime,
            object: playback.player.currentItem
        )
        #expect(!playback.isPlaying)
        #expect(abs(playback.currentTime - playback.duration) < 0.001)
        playback.pause()
        #expect(!playback.isPlaying)
        playback.invalidate()
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(2),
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
