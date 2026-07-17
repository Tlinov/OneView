import AppKit

struct ViewerWindowLayout: Equatable {
    let contentSize: CGSize
    let imageViewportSize: CGSize
}

struct ViewerWindowSizingPolicy {
    static let chromeHeight: CGFloat = 108
    static let minimumViewport = CGSize(width: 580, height: 320)
    static let screenInset: CGFloat = 48

    func layout(
        imagePixelSize: CGSize,
        backingScale: CGFloat,
        visibleScreenSize: CGSize
    ) -> ViewerWindowLayout {
        let naturalSize = CanvasGeometry.naturalPointSize(
            pixelSize: imagePixelSize,
            backingScale: backingScale
        )
        guard naturalSize.width > 0, naturalSize.height > 0 else {
            return ViewerWindowLayout(
                contentSize: CGSize(
                    width: Self.minimumViewport.width,
                    height: Self.minimumViewport.height + Self.chromeHeight
                ),
                imageViewportSize: Self.minimumViewport
            )
        }

        let maximumViewport = CGSize(
            width: max(1, visibleScreenSize.width - Self.screenInset * 2),
            height: max(1, visibleScreenSize.height - Self.screenInset * 2 - Self.chromeHeight)
        )
        let minimumScale = max(
            Self.minimumViewport.width / naturalSize.width,
            Self.minimumViewport.height / naturalSize.height
        )
        let maximumScale = min(
            maximumViewport.width / naturalSize.width,
            maximumViewport.height / naturalSize.height
        )
        let scale = minimumScale <= maximumScale
            ? min(max(1, minimumScale), maximumScale)
            : maximumScale
        let viewport = CGSize(
            width: floor(naturalSize.width * scale),
            height: floor(naturalSize.height * scale)
        )
        let content = CGSize(
            width: max(viewport.width, min(Self.minimumViewport.width, maximumViewport.width)),
            height: viewport.height + Self.chromeHeight
        )
        return ViewerWindowLayout(contentSize: content, imageViewportSize: viewport)
    }
}

@MainActor
final class ViewerWindowSizer {
    private struct FitRequest: Equatable {
        let assetID: URL
        let imagePixelSize: CGSize
        let backingScale: CGFloat
        let visibleScreenSize: CGSize
    }

    private let policy: ViewerWindowSizingPolicy
    private var fittedRequest: FitRequest?

    init(policy: ViewerWindowSizingPolicy = ViewerWindowSizingPolicy()) {
        self.policy = policy
    }

    func fit(window: NSWindow, assetID: URL, imagePixelSize: CGSize) {
        guard let screen = window.screen ?? NSScreen.main else { return }
        let request = FitRequest(
            assetID: assetID,
            imagePixelSize: imagePixelSize,
            backingScale: screen.backingScaleFactor,
            visibleScreenSize: screen.visibleFrame.size
        )
        guard fittedRequest != request else { return }
        let isSubsequentFit = fittedRequest != nil
        fittedRequest = request

        let layout = policy.layout(
            imagePixelSize: request.imagePixelSize,
            backingScale: request.backingScale,
            visibleScreenSize: request.visibleScreenSize
        )
        window.contentMinSize = CGSize(
            width: min(ViewerWindowSizingPolicy.minimumViewport.width, layout.contentSize.width),
            height: 360
        )
        let contentRect = CGRect(origin: .zero, size: layout.contentSize)
        let frameSize = window.frameRect(forContentRect: contentRect).size
        let targetFrame = centeredFrame(
            size: frameSize,
            around: window.frame,
            constrainedTo: screen.visibleFrame
        )
        window.setFrame(targetFrame, display: true, animate: window.isVisible && isSubsequentFit)
    }

    private func centeredFrame(
        size: CGSize,
        around currentFrame: CGRect,
        constrainedTo visibleFrame: CGRect
    ) -> CGRect {
        var origin = CGPoint(
            x: currentFrame.midX - size.width / 2,
            y: currentFrame.midY - size.height / 2
        )
        origin.x = min(max(origin.x, visibleFrame.minX), visibleFrame.maxX - size.width)
        origin.y = min(max(origin.y, visibleFrame.minY), visibleFrame.maxY - size.height)
        return CGRect(origin: origin, size: size)
    }
}
