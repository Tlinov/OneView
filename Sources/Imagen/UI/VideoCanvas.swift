import AppKit
@preconcurrency import AVFoundation
import SwiftUI

struct VideoCanvas: NSViewRepresentable {
    let player: AVPlayer
    let navigateHorizontally: (NavigationDirection) -> Void
    let singleClick: () -> Void

    func makeNSView(context _: Context) -> VideoSurfaceView {
        let view = VideoSurfaceView()
        view.player = player
        view.navigateHorizontally = navigateHorizontally
        view.singleClick = singleClick
        return view
    }

    func updateNSView(_ view: VideoSurfaceView, context _: Context) {
        view.player = player
        view.navigateHorizontally = navigateHorizontally
        view.singleClick = singleClick
    }
}

final class VideoSurfaceView: NSView {
    private let videoLayer = AVPlayerLayer()
    private var mediaNavigationGesture = MediaNavigationGesture()

    var navigateHorizontally: (NavigationDirection) -> Void = { _ in }
    var singleClick: () -> Void = {}

    var player: AVPlayer? {
        get { videoLayer.player }
        set { videoLayer.player = newValue }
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
        window?.makeFirstResponder(self)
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

    override func scrollWheel(with event: NSEvent) {
        if case let .horizontal(direction) = mediaNavigationGesture.consume(event) {
            navigateHorizontally(direction)
        }
    }
}
