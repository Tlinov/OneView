import AppKit
@preconcurrency import AVFoundation
import Foundation
@testable import OneView
import Testing

struct VideoPresentationIntegrationTests {
    @MainActor
    @Test func movedVideoCopiesItsCurrentFileIdentity() {
        let originalURL = URL(fileURLWithPath: "/tmp/oneview-original-video.mov")
        let movedURL = URL(fileURLWithPath: "/tmp/oneview-renamed-video.mov")
        let source = VideoPreparedSource(
            url: originalURL,
            asset: AVURLAsset(url: originalURL),
            sourceFingerprint: "fixture",
            pixelSize: CGSize(width: 640, height: 360),
            duration: 1
        )
        let playback = VideoPlaybackController.load(source) { _, _ in }
        let pasteboard = RecordingMovedVideoPasteboard()
        defer { playback.invalidate() }

        playback.move(to: movedURL)
        playback.canvasView.copyContent(to: pasteboard)

        #expect(playback.sourceURL == movedURL)
        #expect(pasteboard.urls == [movedURL])
    }

    @MainActor
    @Test func sharedCandidateFactoryBuildsTheInteractiveVideoFamily() async throws {
        let url = try #require(
            Bundle.module.url(
                forResource: "video-playback",
                withExtension: "mov",
                subdirectory: "Fixtures"
            )
        )
        let factory = PresentationCandidateFactory(
            resolver: PresentationResolver { _ in .video }
        )

        let candidate = try await factory.makeCandidate(
            for: ImageAsset(url: url),
            options: PresentationCandidateOptions()
        )
        guard case .video = candidate.presentation else {
            Issue.record("Shared candidate factory did not build video")
            await candidate.discard()
            return
        }
        await candidate.discard()
    }

    @MainActor
    @Test func firstFrameReadinessHasOneInjectedBoundedOutcome() async throws {
        let url = try #require(
            Bundle.module.url(
                forResource: "video-playback",
                withExtension: "mov",
                subdirectory: "Fixtures"
            )
        )
        let source = try await VideoPreparedSource.load(url)
        var observedTimeout: Duration?
        var invocationCount = 0
        let playback = VideoPlaybackController.load(source) { _, timeout in
            invocationCount += 1
            observedTimeout = timeout
            throw PresentationPreparationError.timedOut
        }
        let host = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 640, height: 480)
        )
        host.mount(.video(playback))
        defer { playback.invalidate() }

        await #expect(throws: PresentationPreparationError.timedOut) {
            try await playback.prepare()
        }
        #expect(observedTimeout == .seconds(2))
        #expect(invocationCount == 1)
    }

    @MainActor
    @Test func sourceReplacementAtTheFirstFrameBoundaryCannotCommitMixedVideo() async throws {
        let fixtureURL = try #require(
            Bundle.module.url(
                forResource: "video-playback",
                withExtension: "mov",
                subdirectory: "Fixtures"
            )
        )
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-video-source-\(UUID().uuidString).mov")
        try FileManager.default.copyItem(at: fixtureURL, to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try await VideoPreparedSource.load(url)
        let playback = VideoPlaybackController.load(source) { _, _ in
            try Data("replacement".utf8).write(to: url, options: .atomic)
        }
        defer { playback.invalidate() }
        let host = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 640, height: 480)
        )
        host.mount(.video(playback))

        await #expect(
            throws: PresentationPreparationError.sourceChangedDuringPreparation
        ) {
            try await playback.prepare()
        }
    }

    @MainActor
    @Test func pendingVideoWaitsForTheExactNativePlayerViewFrame() async throws {
        let url = try #require(
            Bundle.module.url(
                forResource: "video-playback",
                withExtension: "mov",
                subdirectory: "Fixtures"
            )
        )
        let source = try await VideoPreparedSource.load(url)
        let playback = VideoPlaybackController.load(source)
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
        let source = try await VideoPreparedSource.load(url)
        let playback = VideoPlaybackController.load(source)
        let host = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 640, height: 480)
        )
        host.mount(.video(playback))

        playback.invalidate()

        #expect(playback.canvasView.superview == nil)
        #expect(playback.canvasView.player == nil)
    }
}

private final class RecordingMovedVideoPasteboard: OneViewPasteboardWriting {
    private(set) var urls: [URL] = []

    func clearContents() -> Int {
        1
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
