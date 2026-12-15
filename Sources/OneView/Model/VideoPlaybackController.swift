@preconcurrency import AVFoundation
import Combine
import CoreGraphics
import Foundation

@MainActor
package final class VideoPlaybackController: ObservableObject {
    typealias FirstFrameReadiness = @MainActor (
        VideoCanvasView,
        Duration
    ) async throws -> Void

    package let player: AVPlayer
    package let canvasView: VideoCanvasView
    package let pixelSize: CGSize
    package let duration: TimeInterval

    private(set) var sourceURL: URL
    private let sourceFingerprint: String
    @Published package private(set) var currentTime: TimeInterval = 0
    @Published package private(set) var isPlaying = false
    @Published package private(set) var isMuted = false

    private var timeObserver: VideoObserverToken?
    private var endObserver: VideoObserverToken?
    private var interruptionObservers: [VideoObserverToken] = []
    private var timeControlObserver: NSKeyValueObservation?
    private var muteObserver: NSKeyValueObservation?
    private var preparationTask: Task<Void, Error>?
    private let firstFrameReadiness: FirstFrameReadiness
    private var isPrepared = false
    private var isInvalidated = false

    static func load(_ source: VideoPreparedSource) -> VideoPlaybackController {
        load(source, firstFrameReadiness: VideoFirstFrameProbe.wait)
    }

    static func load(
        _ source: VideoPreparedSource,
        firstFrameReadiness: @escaping FirstFrameReadiness
    ) -> VideoPlaybackController {
        VideoPlaybackController(
            sourceURL: source.url,
            sourceFingerprint: source.sourceFingerprint,
            playerItem: AVPlayerItem(asset: source.asset),
            pixelSize: source.pixelSize,
            duration: source.duration,
            firstFrameReadiness: firstFrameReadiness
        )
    }

    private init(
        sourceURL: URL,
        sourceFingerprint: String,
        playerItem: AVPlayerItem,
        pixelSize: CGSize,
        duration: TimeInterval,
        firstFrameReadiness: @escaping FirstFrameReadiness
    ) {
        player = AVPlayer(playerItem: playerItem)
        canvasView = VideoCanvasView()
        self.sourceURL = sourceURL
        self.sourceFingerprint = sourceFingerprint
        self.pixelSize = pixelSize
        self.duration = duration
        self.firstFrameReadiness = firstFrameReadiness
        canvasView.player = player
        canvasView.representedURL = sourceURL
        canvasView.frame.size = pixelSize
        observePlayback()
    }

    isolated deinit {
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

    package func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        preparationTask?.cancel()
        preparationTask = nil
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
        muteObserver?.invalidate()
        muteObserver = nil
        canvasView.invalidate()
    }

    package func move(to url: URL) {
        sourceURL = url.standardizedFileURL
        canvasView.representedURL = sourceURL
    }

    package func prepare() async throws {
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

    package func togglePlayback() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    package func play() {
        if currentTime >= duration - 0.01 {
            seek(to: 0)
        }
        player.play()
    }

    package func pause() {
        player.pause()
    }

    package func toggleMuted() {
        player.isMuted.toggle()
    }

    package func seek(to time: TimeInterval) {
        performSeek(to: constrainedTime(time), tolerance: .zero)
    }

    package func acceptObservedTime(_ time: TimeInterval) {
        guard time.isFinite else { return }
        currentTime = constrainedTime(time)
    }

    package func acceptPlaybackEnded() {
        isPlaying = false
        currentTime = duration
    }

    package func acceptPlaybackStatus(_ status: AVPlayer.TimeControlStatus) {
        isPlaying = status == .playing
    }

    package func acceptPlaybackInterruption() {
        isPlaying = false
    }

    package func acceptMuted(_ isMuted: Bool) {
        self.isMuted = isMuted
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
        muteObserver = player.observe(
            \.isMuted,
            options: [.initial, .new]
        ) { [weak self] player, _ in
            Task { @MainActor [weak self] in
                self?.acceptMuted(player.isMuted)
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
        try await firstFrameReadiness(canvasView, .seconds(2))
        try Task.checkCancellation()
        guard !isInvalidated else { throw CancellationError() }
        guard sourceFingerprint == FileContentFingerprint.make(for: sourceURL) else {
            throw PresentationPreparationError.sourceChangedDuringPreparation
        }
        canvasView.layoutSubtreeIfNeeded()
        guard canvasView.hasDrawableFrame else {
            throw PresentationPreparationError.renderingFailed
        }
        isPrepared = true
    }
}

private enum VideoFirstFrameProbe {
    @MainActor
    static func wait(
        for canvasView: VideoCanvasView,
        timeout: Duration
    ) async throws {
        guard canvasView.bounds.width > 0, canvasView.bounds.height > 0 else {
            throw PresentationPreparationError.renderingFailed
        }
        if canvasView.hasDrawableFrame { return }

        let events = canvasView.readyForDisplayEvents()
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for await isReady in events {
                    try Task.checkCancellation()
                    if isReady { return }
                }
                throw CancellationError()
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw PresentationPreparationError.timedOut
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else {
                throw CancellationError()
            }
            return result
        }
    }
}

private final class VideoObserverToken {
    let value: Any

    init(_ value: Any) {
        self.value = value
    }
}
