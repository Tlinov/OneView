import AppKit
@preconcurrency import AVFoundation
import SwiftUI

struct VideoCanvas: NSViewRepresentable {
    let player: AVPlayer
    let navigateHorizontally: (HorizontalNavigationDirection) -> Void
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
    private var horizontalNavigationGesture = HorizontalNavigationGesture()

    var navigateHorizontally: (HorizontalNavigationDirection) -> Void = { _ in }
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

    override func mouseUp(with event: NSEvent) {
        guard event.clickCount == 1 else { return }
        singleClick()
    }

    override func scrollWheel(with event: NSEvent) {
        if let direction = horizontalNavigationGesture.consume(event) {
            navigateHorizontally(direction)
        }
    }
}
