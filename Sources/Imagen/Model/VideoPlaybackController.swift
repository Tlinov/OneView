@preconcurrency import AVFoundation
import Combine
import CoreGraphics
import Foundation

enum VideoPlaybackError: LocalizedError {
    case unreadable

    var errorDescription: String? {
        "Не удалось открыть видео"
    }
}

@MainActor
final class VideoPlaybackController: ObservableObject {
    let player: AVPlayer
    let pixelSize: CGSize
    let duration: TimeInterval

    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var isPlaying = false

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    static func load(_ url: URL) async throws -> VideoPlaybackController {
        let asset = AVURLAsset(url: url)
        guard try await asset.load(.isPlayable),
              let track = try await asset.loadTracks(withMediaType: .video).first
        else {
            throw VideoPlaybackError.unreadable
        }

        let duration = try await asset.load(.duration).seconds
        let naturalSize = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let transformed = CGRect(origin: .zero, size: naturalSize).applying(transform)
        let pixelSize = CGSize(width: abs(transformed.width), height: abs(transformed.height))
        guard duration.isFinite, duration > 0, pixelSize.width > 0, pixelSize.height > 0 else {
            throw VideoPlaybackError.unreadable
        }

        return VideoPlaybackController(
            playerItem: AVPlayerItem(asset: asset),
            pixelSize: pixelSize,
            duration: duration
        )
    }

    private init(playerItem: AVPlayerItem, pixelSize: CGSize, duration: TimeInterval) {
        player = AVPlayer(playerItem: playerItem)
        self.pixelSize = pixelSize
        self.duration = duration
        observePlayback()
    }

    func invalidate() {
        pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }

    func togglePlayback() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        if currentTime >= duration - 0.01 {
            seek(to: 0)
        }
        player.play()
        isPlaying = true
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func seek(to time: TimeInterval) {
        let target = min(max(time, 0), duration)
        currentTime = target
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    private func observePlayback() {
        let interval = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            DispatchQueue.main.async {
                guard let self, time.seconds.isFinite else { return }
                self.currentTime = min(max(time.seconds, 0), self.duration)
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.currentTime = self.duration
                self.isPlaying = false
            }
        }
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    }
}
