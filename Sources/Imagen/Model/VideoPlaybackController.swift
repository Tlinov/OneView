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

    private var timeObserver: VideoObserverToken?
    private var endObserver: VideoObserverToken?
    private var previewSeekTask: Task<Void, Never>?
    private var isScrubbing = false

    static func load(_ url: URL) async throws -> VideoPlaybackController {
        try Task.checkCancellation()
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

        try Task.checkCancellation()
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

    deinit {
        previewSeekTask?.cancel()
        player.pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver.value)
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver.value)
        }
    }

    func invalidate() {
        previewSeekTask?.cancel()
        previewSeekTask = nil
        isScrubbing = false
        pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver.value)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver.value)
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
        previewSeekTask?.cancel()
        previewSeekTask = nil
        isScrubbing = false
        performSeek(to: constrainedTime(time), tolerance: .zero)
    }

    func previewSeek(to time: TimeInterval) {
        let target = constrainedTime(time)
        isScrubbing = true
        currentTime = target
        previewSeekTask?.cancel()
        previewSeekTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard let self, !Task.isCancelled else { return }
            previewSeekTask = nil
            performSeek(
                to: target,
                tolerance: CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
            )
        }
    }

    func commitPreviewSeek() {
        previewSeekTask?.cancel()
        previewSeekTask = nil
        performSeek(to: currentTime, tolerance: .zero)
        isScrubbing = false
    }

    func acceptObservedTime(_ time: TimeInterval) {
        guard !isScrubbing, time.isFinite else { return }
        currentTime = constrainedTime(time)
    }

    func acceptPlaybackEnded() {
        isPlaying = false
        guard !isScrubbing else { return }
        currentTime = duration
    }

    private func performSeek(to target: TimeInterval, tolerance: CMTime) {
        currentTime = target
        player.currentItem?.cancelPendingSeeks()
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: tolerance,
            toleranceAfter: tolerance
        )
    }

    private func constrainedTime(_ time: TimeInterval) -> TimeInterval {
        min(max(time, 0), duration)
    }

    private func observePlayback() {
        let interval = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
        timeObserver = VideoObserverToken(
            player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                DispatchQueue.main.async {
                    self?.acceptObservedTime(time.seconds)
                }
            }
        )
        endObserver = VideoObserverToken(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async {
                self?.acceptPlaybackEnded()
            }
        })
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    }
}

private final class VideoObserverToken: @unchecked Sendable {
    let value: Any

    init(_ value: Any) {
        self.value = value
    }
}
