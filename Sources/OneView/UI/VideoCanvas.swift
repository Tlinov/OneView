import AppKit
@preconcurrency import AVFoundation
import SwiftUI

struct VideoCanvas: NSViewRepresentable {
    let surface: VideoSurfaceView
    let accessibilityName: String
    let singleClick: () -> Void
    var presentationDidMount: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context _: Context) -> VideoSurfaceView {
        PresentationMountMeasurement.make {
            surface.singleClick = singleClick
            surface.updateAccessibility(name: accessibilityName)
            return surface
        }
    }

    func updateNSView(_ view: VideoSurfaceView, context: Context) {
        context.coordinator.mountReceipt.update(onFirstMount: presentationDidMount) {
            view.singleClick = singleClick
            view.updateAccessibility(name: accessibilityName)
        }
    }

    final class Coordinator {
        let mountReceipt = PresentationMountReceipt()
    }
}

final class VideoSurfaceView: NSView {
    private let videoLayer = AVPlayerLayer()
    private var didClaimInitialFocus = false

    var singleClick: () -> Void = {}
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
            continuation.onTermination = { _ in owner.invalidate() }
        }
    }

    func invalidate() {
        videoLayer.player = nil
        representedURL = nil
        removeFromSuperview()
    }

    func updateAccessibility(name: String) {
        setAccessibilityRole(.image)
        setAccessibilityLabel(name)
    }

    override func makeBackingLayer() -> CALayer {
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

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override var acceptsFirstResponder: Bool {
        true
    }

    override func viewDidMoveToWindow() {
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

    override func mouseUp(with event: NSEvent) {
        guard event.clickCount == 1 else { return }
        singleClick()
    }
}

private final class VideoLayerObservationOwner: @unchecked Sendable {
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
