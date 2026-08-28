import AppKit
@preconcurrency import AVFoundation
@preconcurrency import AVKit

/// The one native video frame owned by a `VideoPlaybackController`.
///
/// AVKit renders the authored movie, while `inputSurface` gives that frame the
/// same click, copy, window-drag, and actual-size behavior as every media
/// canvas. Playback controls live in the viewer overlay and keep screen-space
/// geometry while the movie fits, zooms, and pans.
package final class VideoCanvasView: NSView {
    let inputSurface = CanvasImageView()
    let playbackView = AVPlayerView()

    package var singleClick: () -> Void {
        get { inputSurface.singleClick }
        set { inputSurface.singleClick = newValue }
    }

    package var player: AVPlayer? {
        get { playbackView.player }
        set { playbackView.player = newValue }
    }

    package var representedURL: URL? {
        didSet { inputSurface.assetURL = representedURL }
    }

    private var activeWindowTransitionRevision: UInt64?
    private var lastWindowTransitionRevision: UInt64 = 0

    var hasDrawableFrame: Bool {
        bounds.width > 0 && bounds.height > 0 && playbackView.isReadyForDisplay
    }

    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureCanvas()
    }

    package convenience init() {
        self.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override package var isFlipped: Bool {
        true
    }

    override package var mouseDownCanMoveWindow: Bool {
        true
    }

    override package func layout() {
        super.layout()
        synchronizeNativeViewport()
    }

    private func synchronizeNativeViewport() {
        playbackView.frame = bounds
        inputSurface.frame = bounds
    }

    /// AVPlayerView's public readiness signal belongs to the exact AVKit view
    /// mounted inside this canvas, tying first-frame preparation to the frame
    /// that becomes visible.
    func readyForDisplayEvents() -> AsyncStream<Bool> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let observation = playbackView.observe(
                \.isReadyForDisplay,
                options: [.initial, .new]
            ) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    continuation.yield(playbackView.isReadyForDisplay)
                }
            }
            let owner = VideoCanvasObservationOwner(observation)
            continuation.onTermination = { _ in
                Task { @MainActor in owner.invalidate() }
            }
        }
    }

    func invalidate() {
        activeWindowTransitionRevision = nil
        player = nil
        representedURL = nil
        removeFromSuperview()
    }

    package func updateAccessibility(name: String) {
        setAccessibilityRole(.group)
        setAccessibilityLabel(name)
        inputSurface.setAccessibilityLabel(name)
    }

    private func configureCanvas() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true

        playbackView.frame = bounds
        playbackView.autoresizingMask = [.width, .height]
        playbackView.controlsStyle = .none
        playbackView.videoGravity = .resizeAspect
        playbackView.allowsMagnification = false
        playbackView.showsSharingServiceButton = false
        playbackView.showsFullScreenToggleButton = false
        playbackView.allowsPictureInPicturePlayback = false
        playbackView.allowsVideoFrameAnalysis = false
        playbackView.speeds = []
        addSubview(playbackView)

        inputSurface.frame = bounds
        inputSurface.autoresizingMask = [.width, .height]
        inputSurface.setAccessibilityRole(.image)
        inputSurface.setAccessibilityIdentifier("viewer.presentation.video")
        addSubview(inputSurface)
    }
}

extension VideoCanvasView: ImageCanvasDocumentScaling {
    func imageCanvasSetMagnification(_ magnification: CGFloat, centeredAt _: CGPoint) {
        guard magnification.isFinite, magnification > 0 else { return }
        synchronizeNativeViewport()
        playbackView.layoutSubtreeIfNeeded()
    }
}

extension VideoCanvasView: ImageCanvasWindowTargetResponding {
    func imageCanvasWindowSurfaceTransitionDidChange(
        _ change: ImageCanvasWindowSurfaceTransitionChange
    ) {
        switch change {
        case let .active(transition):
            guard transition.revision > lastWindowTransitionRevision else { return }
            lastWindowTransitionRevision = transition.revision
            activeWindowTransitionRevision = transition.revision
            playbackView.videoGravity = .resize
        case let .retired(revision):
            guard activeWindowTransitionRevision == revision else { return }
            activeWindowTransitionRevision = nil
            playbackView.videoGravity = .resizeAspect
        }
    }
}

@MainActor
private final class VideoCanvasObservationOwner {
    private let observation: NSKeyValueObservation

    init(_ observation: NSKeyValueObservation) {
        self.observation = observation
    }

    func invalidate() {
        observation.invalidate()
    }

    deinit {
        observation.invalidate()
    }
}
