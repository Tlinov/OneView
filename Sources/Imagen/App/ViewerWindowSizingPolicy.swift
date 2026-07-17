import AppKit

struct ViewerWindowLayout: Equatable {
    let contentSize: CGSize
    let imageViewportSize: CGSize
}

struct ViewerWindowSizingPolicy {
    static let chromeHeight: CGFloat = 108
    static let minimumViewport = CGSize(width: 580, height: 320)

    func layout(
        imagePixelSize: CGSize,
        backingScale: CGFloat,
        availableContentSize: CGSize
    ) -> ViewerWindowLayout {
        let naturalSize = CanvasGeometry.naturalPointSize(
            pixelSize: imagePixelSize,
            backingScale: backingScale
        )
        let maximumViewport = CGSize(
            width: max(1, availableContentSize.width),
            height: max(1, availableContentSize.height - Self.chromeHeight)
        )
        let minimumViewport = CGSize(
            width: min(Self.minimumViewport.width, maximumViewport.width),
            height: min(Self.minimumViewport.height, maximumViewport.height)
        )
        guard naturalSize.width > 0, naturalSize.height > 0 else {
            return ViewerWindowLayout(
                contentSize: CGSize(
                    width: minimumViewport.width,
                    height: minimumViewport.height + Self.chromeHeight
                ),
                imageViewportSize: minimumViewport
            )
        }

        let minimumScale = max(
            minimumViewport.width / naturalSize.width,
            minimumViewport.height / naturalSize.height
        )
        let maximumScale = min(
            maximumViewport.width / naturalSize.width,
            maximumViewport.height / naturalSize.height
        )
        let scale = min(max(1, min(minimumScale, maximumScale)), maximumScale)
        let viewport = CGSize(
            width: floor(naturalSize.width * scale),
            height: floor(naturalSize.height * scale)
        )
        return ViewerWindowLayout(
            contentSize: CGSize(
                width: max(viewport.width, minimumViewport.width),
                height: viewport.height + Self.chromeHeight
            ),
            imageViewportSize: viewport
        )
    }

    func zoomedFrame(
        currentFrame: CGRect,
        visibleFrame: CGRect,
        minimumFrameSize: CGSize,
        factor: CGFloat
    ) -> CGRect {
        guard factor.isFinite, factor > 0,
              visibleFrame.width > 0, visibleFrame.height > 0
        else { return currentFrame }

        let minimumWidth = min(max(1, minimumFrameSize.width), visibleFrame.width)
        let minimumHeight = min(max(1, minimumFrameSize.height), visibleFrame.height)
        let width = min(max(currentFrame.width * factor, minimumWidth), visibleFrame.width)
        let height = min(max(currentFrame.height * factor, minimumHeight), visibleFrame.height)

        if width == visibleFrame.width, height == visibleFrame.height {
            return visibleFrame
        }

        let origin = CGPoint(
            x: min(
                max(currentFrame.midX - width / 2, visibleFrame.minX),
                visibleFrame.maxX - width
            ),
            y: min(
                max(currentFrame.midY - height / 2, visibleFrame.minY),
                visibleFrame.maxY - height
            )
        )
        return CGRect(origin: origin, size: CGSize(width: width, height: height))
    }
}

@MainActor
final class ViewerWindowSizer {
    private struct FitRequest: Equatable {
        let assetID: URL
        let imagePixelSize: CGSize
        let backingScale: CGFloat
        let availableContentSize: CGSize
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
            availableContentSize: window.contentRect(forFrameRect: screen.visibleFrame).size
        )
        guard fittedRequest != request else { return }
        let isSubsequentFit = fittedRequest != nil
        fittedRequest = request

        let layout = policy.layout(
            imagePixelSize: request.imagePixelSize,
            backingScale: request.backingScale,
            availableContentSize: request.availableContentSize
        )
        window.contentMinSize = CGSize(
            width: min(ViewerWindowSizingPolicy.minimumViewport.width, layout.contentSize.width),
            height: min(360, layout.contentSize.height)
        )
        let targetSize = window.frameRect(
            forContentRect: CGRect(origin: .zero, size: layout.contentSize)
        ).size
        let targetFrame = constrainedFrame(
            size: targetSize,
            around: window.frame,
            visibleFrame: screen.visibleFrame
        )
        window.setFrame(targetFrame, display: true, animate: window.isVisible && isSubsequentFit)
    }

    func zoom(window: NSWindow, factor: CGFloat) -> Bool {
        guard fittedRequest != nil, let screen = window.screen ?? NSScreen.main else { return false }
        let minimumFrameSize = window.frameRect(
            forContentRect: CGRect(origin: .zero, size: window.contentMinSize)
        ).size
        let targetFrame = policy.zoomedFrame(
            currentFrame: window.frame,
            visibleFrame: screen.visibleFrame,
            minimumFrameSize: minimumFrameSize,
            factor: factor
        )
        guard targetFrame != window.frame else { return false }

        window.setFrame(targetFrame, display: true)
        return true
    }

    private func constrainedFrame(
        size: CGSize,
        around currentFrame: CGRect,
        visibleFrame: CGRect
    ) -> CGRect {
        let targetSize = CGSize(
            width: min(size.width, visibleFrame.width),
            height: min(size.height, visibleFrame.height)
        )
        let origin = CGPoint(
            x: min(
                max(currentFrame.midX - targetSize.width / 2, visibleFrame.minX),
                visibleFrame.maxX - targetSize.width
            ),
            y: min(
                max(currentFrame.midY - targetSize.height / 2, visibleFrame.minY),
                visibleFrame.maxY - targetSize.height
            )
        )
        return CGRect(origin: origin, size: targetSize)
    }
}
