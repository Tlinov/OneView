import AppKit
@preconcurrency import AVFoundation
import SwiftUI

struct VideoCanvas: NSViewRepresentable {
    let surface: VideoSurfaceView
    let singleClick: () -> Void

    func makeNSView(context _: Context) -> VideoSurfaceView {
        surface.singleClick = singleClick
        return surface
    }

    func updateNSView(_ view: VideoSurfaceView, context _: Context) {
        view.singleClick = singleClick
    }
}

final class VideoSurfaceView: NSView {
    private let videoLayer = AVPlayerLayer()
    private var didClaimInitialFocus = false

    var singleClick: () -> Void = {}

    var player: AVPlayer? {
        get { videoLayer.player }
        set { videoLayer.player = newValue }
    }

    var hasDrawableFrame: Bool {
        bounds.width > 0 && bounds.height > 0 && videoLayer.isReadyForDisplay
    }

    func invalidate() {
        videoLayer.player = nil
        removeFromSuperview()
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
        copyContent(to: .general)
    }

    func copyContent(to pasteboard: NSPasteboard) {
        guard let url = (player?.currentItem?.asset as? AVURLAsset)?.url else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
    }

    override func mouseUp(with event: NSEvent) {
        guard event.clickCount == 1 else { return }
        singleClick()
    }
}
