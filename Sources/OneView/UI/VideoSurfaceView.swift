import AppKit
@preconcurrency import AVFoundation

package final class VideoSurfaceView: NSView {
    private let videoLayer = AVPlayerLayer()
    private var didClaimInitialFocus = false

    package var singleClick: () -> Void = {}
    var representedURL: URL?

    var player: AVPlayer? {
        get { videoLayer.player }
        set { videoLayer.player = newValue }
    }

    var hasDrawableFrame: Bool {
        bounds.width > 0 && bounds.height > 0 && videoLayer.isReadyForDisplay
    }

    /// AVPlayerLayer owns first-frame readiness. Exposing its KVO signal as a
    /// bounded stream lets the presentation lifecycle wait without polling the
    /// main run loop or guessing from the view hierarchy.
    func readyForDisplayEvents() -> AsyncStream<Bool> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let observation = videoLayer.observe(
                \.isReadyForDisplay,
                options: [.initial, .new]
            ) { layer, _ in
                continuation.yield(layer.isReadyForDisplay)
            }
            let owner = VideoLayerObservationOwner(observation)
            continuation.onTermination = { _ in
                Task { @MainActor in owner.invalidate() }
            }
        }
    }

    func invalidate() {
        videoLayer.player = nil
        representedURL = nil
        removeFromSuperview()
    }

    package func updateAccessibility(name: String) {
        setAccessibilityRole(.image)
        setAccessibilityLabel(name)
    }

    override package func makeBackingLayer() -> CALayer {
        videoLayer
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        videoLayer.videoGravity = .resizeAspect
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        videoLayer.videoGravity = .resizeAspect
        wantsLayer = true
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
        guard event.clickCount == 1 else { return }
        singleClick()
    }
}

@MainActor
private final class VideoLayerObservationOwner {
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
