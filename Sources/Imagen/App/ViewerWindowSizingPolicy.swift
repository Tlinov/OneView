import AppKit

struct ViewerWindowSizingPolicy {
    static let minimumViewport = CGSize(width: 360, height: 240)

    func fittedContentSize(
        imagePixelSize: CGSize,
        backingScale: CGFloat,
        availableContentSize: CGSize
    ) -> CGSize {
        let naturalSize = CanvasGeometry.naturalPointSize(
            pixelSize: imagePixelSize,
            backingScale: backingScale
        )
        let maximumSize = CGSize(
            width: max(1, availableContentSize.width),
            height: max(1, availableContentSize.height)
        )
        let minimumSize = CGSize(
            width: min(Self.minimumViewport.width, maximumSize.width),
            height: min(Self.minimumViewport.height, maximumSize.height)
        )
        guard naturalSize.width > 0, naturalSize.height > 0 else {
            return minimumSize
        }

        let minimumScale = max(
            minimumSize.width / naturalSize.width,
            minimumSize.height / naturalSize.height
        )
        let maximumScale = min(
            maximumSize.width / naturalSize.width,
            maximumSize.height / naturalSize.height
        )
        let scale = min(max(1, min(minimumScale, maximumScale)), maximumScale)
        return CGSize(
            width: max(floor(naturalSize.width * scale), minimumSize.width),
            height: max(floor(naturalSize.height * scale), minimumSize.height)
        )
    }

    func zoomedFrame(
        currentFrame: CGRect,
        fittedFrameSize: CGSize,
        visibleFrame: CGRect,
        minimumFrameSize: CGSize,
        magnification: CGFloat
    ) -> CGRect {
        guard magnification.isFinite, magnification > 0,
              fittedFrameSize.width > 0, fittedFrameSize.height > 0,
              visibleFrame.width > 0, visibleFrame.height > 0
        else { return currentFrame }

        let minimumWidth = min(max(1, minimumFrameSize.width), visibleFrame.width)
        let minimumHeight = min(max(1, minimumFrameSize.height), visibleFrame.height)
        let effectiveMagnification = max(
            magnification,
            minimumMagnification(
                fittedFrameSize: fittedFrameSize,
                minimumFrameSize: CGSize(width: minimumWidth, height: minimumHeight)
            )
        )
        let width = min(fittedFrameSize.width * effectiveMagnification, visibleFrame.width)
        let height = min(fittedFrameSize.height * effectiveMagnification, visibleFrame.height)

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

    func minimumMagnification(fittedFrameSize: CGSize, minimumFrameSize: CGSize) -> CGFloat {
        guard fittedFrameSize.width > 0, fittedFrameSize.height > 0 else { return 1 }
        return max(
            minimumFrameSize.width / fittedFrameSize.width,
            minimumFrameSize.height / fittedFrameSize.height
        )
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
    private var fittedFrameSize: CGSize = .zero
    private var windowMagnification: CGFloat = 1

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

        let contentSize = policy.fittedContentSize(
            imagePixelSize: request.imagePixelSize,
            backingScale: request.backingScale,
            availableContentSize: request.availableContentSize
        )
        window.contentMinSize = CGSize(
            width: min(ViewerWindowSizingPolicy.minimumViewport.width, contentSize.width),
            height: min(ViewerWindowSizingPolicy.minimumViewport.height, contentSize.height)
        )
        let targetSize = window.frameRect(
            forContentRect: CGRect(origin: .zero, size: contentSize)
        ).size
        fittedFrameSize = targetSize
        windowMagnification = 1
        let targetFrame = constrainedFrame(
            size: targetSize,
            around: window.frame,
            visibleFrame: screen.visibleFrame
        )
        window.setFrame(targetFrame, display: true, animate: window.isVisible && isSubsequentFit)
    }

    func zoom(window: NSWindow, factor: CGFloat) -> Bool {
        guard fittedRequest != nil,
              factor.isFinite, factor > 0,
              let screen = window.screen ?? NSScreen.main
        else { return false }
        let minimumFrameSize = window.frameRect(
            forContentRect: CGRect(origin: .zero, size: window.contentMinSize)
        ).size
        let nextMagnification = max(
            windowMagnification * factor,
            policy.minimumMagnification(
                fittedFrameSize: fittedFrameSize,
                minimumFrameSize: minimumFrameSize
            )
        )
        let targetFrame = policy.zoomedFrame(
            currentFrame: window.frame,
            fittedFrameSize: fittedFrameSize,
            visibleFrame: screen.visibleFrame,
            minimumFrameSize: minimumFrameSize,
            magnification: nextMagnification
        )
        guard targetFrame != window.frame else { return false }

        windowMagnification = nextMagnification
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
