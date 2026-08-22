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

struct VideoPreparedSource: @unchecked Sendable {
    let url: URL
    let asset: AVURLAsset
    let pixelSize: CGSize
    let duration: TimeInterval

    static func load(_ url: URL) async throws -> VideoPreparedSource {
        try await PresentationInstrumentation.measure("PrepareSource") {
            try Task.checkCancellation()
            let url = url.standardizedFileURL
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
            return VideoPreparedSource(
                url: url,
                asset: asset,
                pixelSize: pixelSize,
                duration: duration
            )
        }
    }
}

@MainActor
final class VideoPlaybackController: ObservableObject {
    let player: AVPlayer
    let canvasView: VideoSurfaceView
    let pixelSize: CGSize
    let duration: TimeInterval

    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var isPlaying = false

    private var timeObserver: VideoObserverToken?
    private var endObserver: VideoObserverToken?
    private var interruptionObservers: [VideoObserverToken] = []
    private var timeControlObserver: NSKeyValueObservation?
    private var previewSeekTask: Task<Void, Never>?
    private var preparationTask: Task<Void, Error>?
    private var isScrubbing = false
    private var isPrepared = false
    private var isInvalidated = false

    static func load(_ url: URL) async throws -> VideoPlaybackController {
        let source = try await VideoPreparedSource.load(url)
        try Task.checkCancellation()
        return load(source)
    }

    static func load(_ source: VideoPreparedSource) -> VideoPlaybackController {
        VideoPlaybackController(
            playerItem: AVPlayerItem(asset: source.asset),
            pixelSize: source.pixelSize,
            duration: source.duration
        )
    }

    private init(playerItem: AVPlayerItem, pixelSize: CGSize, duration: TimeInterval) {
        player = AVPlayer(playerItem: playerItem)
        canvasView = VideoSurfaceView()
        self.pixelSize = pixelSize
        self.duration = duration
        canvasView.player = player
        canvasView.frame.size = pixelSize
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
        for observer in interruptionObservers {
            NotificationCenter.default.removeObserver(observer.value)
        }
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        preparationTask?.cancel()
        preparationTask = nil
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
        for observer in interruptionObservers {
            NotificationCenter.default.removeObserver(observer.value)
        }
        interruptionObservers.removeAll()
        timeControlObserver?.invalidate()
        timeControlObserver = nil
        canvasView.invalidate()
    }

    func prepare() async throws {
        if isPrepared { return }
        guard !isInvalidated else { throw CancellationError() }
        if let preparationTask {
            try await preparationTask.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { throw CancellationError() }
            try await waitForFirstFrame()
        }
        preparationTask = task
        do {
            try await task.value
            preparationTask = nil
        } catch {
            preparationTask = nil
            throw error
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
    }

    func pause() {
        player.pause()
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

    func acceptPlaybackStatus(_ status: AVPlayer.TimeControlStatus) {
        isPlaying = status == .playing
    }

    func acceptPlaybackInterruption() {
        isPlaying = false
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
                MainActor.assumeIsolated {
                    self?.acceptObservedTime(time.seconds)
                }
            }
        )
        endObserver = VideoObserverToken(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.acceptPlaybackEnded()
            }
        })
        for name in [
            AVPlayerItem.playbackStalledNotification,
            AVPlayerItem.failedToPlayToEndTimeNotification,
        ] {
            interruptionObservers.append(VideoObserverToken(
                NotificationCenter.default.addObserver(
                    forName: name,
                    object: player.currentItem,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.acceptPlaybackInterruption()
                    }
                }
            ))
        }
        timeControlObserver = player.observe(
            \.timeControlStatus,
            options: [.initial, .new]
        ) { [weak self] player, _ in
            Task { @MainActor [weak self] in
                self?.acceptPlaybackStatus(player.timeControlStatus)
            }
        }
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func waitForFirstFrame() async throws {
        let signposter = PresentationInstrumentation.signposter
        let surfaceInterval = signposter.beginInterval(
            "PrepareSurface",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("PrepareSurface", surfaceInterval) }

        canvasView.layoutSubtreeIfNeeded()
        let frameInterval = signposter.beginInterval(
            "FirstExactFrame",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("FirstExactFrame", frameInterval) }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(4))
        while clock.now < deadline {
            try Task.checkCancellation()
            guard !isInvalidated else { throw CancellationError() }
            canvasView.layoutSubtreeIfNeeded()
            if canvasView.hasDrawableFrame {
                isPrepared = true
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw PresentationPreparationError.timedOut
    }
}

private final class VideoObserverToken: @unchecked Sendable {
    let value: Any

    init(_ value: Any) {
        self.value = value
    }
}
