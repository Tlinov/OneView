import AppKit
@preconcurrency import AVFoundation
@preconcurrency import AVKit

package final class VideoSurfaceView: AVPlayerView {
    private var didClaimInitialFocus = false

    package var singleClick: () -> Void = {}
    var representedURL: URL?

    var hasDrawableFrame: Bool {
        bounds.width > 0 && bounds.height > 0 && isReadyForDisplay
    }

    /// AVPlayerView owns both the exact video frame and its native controls.
    /// Its public readiness signal keeps preparation tied to that same surface.
    func readyForDisplayEvents() -> AsyncStream<Bool> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let observation = observe(
                \.isReadyForDisplay,
                options: [.initial, .new]
            ) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    continuation.yield(isReadyForDisplay)
                }
            }
            let owner = VideoSurfaceObservationOwner(observation)
            continuation.onTermination = { _ in
                Task { @MainActor in owner.invalidate() }
            }
        }
    }

    func invalidate() {
        player = nil
        representedURL = nil
        removeFromSuperview()
    }

    package func updateAccessibility(name: String) {
        setAccessibilityRole(.group)
        setAccessibilityLabel(name)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configurePlaybackSurface()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configurePlaybackSurface()
    }

    override package func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override package var acceptsFirstResponder: Bool {
        true
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !didClaimInitialFocus else { return }
        didClaimInitialFocus = true
        window.makeFirstResponder(self)
    }

    @objc func copy(_: Any?) {
        copyContent(to: NSPasteboard.general)
    }

    func copyContent(to pasteboard: any OneViewPasteboardWriting) {
        guard let representedURL else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects([representedURL as NSURL])
    }

    override package func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        guard event.clickCount == 1 else { return }
        singleClick()
    }

    private func configurePlaybackSurface() {
        controlsStyle = .floating
        videoGravity = .resizeAspect
        showsSharingServiceButton = false
        showsFullScreenToggleButton = false
        allowsPictureInPicturePlayback = false
        allowsVideoFrameAnalysis = false
        speeds = []
    }
}

@MainActor
private final class VideoSurfaceObservationOwner {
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
