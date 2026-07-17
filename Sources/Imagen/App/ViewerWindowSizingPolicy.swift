import CoreGraphics

struct ViewerWindowSizingPolicy {
    static let minimumViewport = CGSize(width: 360, height: 240)

    func fittedContentSize(
        imagePointSize: CGSize,
        availableContentSize: CGSize
    ) -> CGSize {
        let maximumSize = CGSize(
            width: max(1, availableContentSize.width),
            height: max(1, availableContentSize.height)
        )
        let minimumSize = CGSize(
            width: min(Self.minimumViewport.width, maximumSize.width),
            height: min(Self.minimumViewport.height, maximumSize.height)
        )
        guard imagePointSize.width > 0, imagePointSize.height > 0 else {
            return minimumSize
        }

        let minimumScale = max(
            minimumSize.width / imagePointSize.width,
            minimumSize.height / imagePointSize.height
        )
        let maximumScale = min(
            maximumSize.width / imagePointSize.width,
            maximumSize.height / imagePointSize.height
        )
        let scale = min(max(1, minimumScale), maximumScale)
        return CGSize(
            width: imagePointSize.width * scale,
            height: imagePointSize.height * scale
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
        return constrainedFrame(
            size: CGSize(
                width: fittedFrameSize.width * effectiveMagnification,
                height: fittedFrameSize.height * effectiveMagnification
            ),
            around: currentFrame,
            visibleFrame: visibleFrame
        )
    }

    func minimumMagnification(fittedFrameSize: CGSize, minimumFrameSize: CGSize) -> CGFloat {
        guard fittedFrameSize.width > 0, fittedFrameSize.height > 0 else { return 1 }
        return max(
            minimumFrameSize.width / fittedFrameSize.width,
            minimumFrameSize.height / fittedFrameSize.height
        )
    }

    func maximumMagnification(fittedFrameSize: CGSize, maximumFrameSize: CGSize) -> CGFloat {
        guard fittedFrameSize.width > 0, fittedFrameSize.height > 0,
              maximumFrameSize.width > 0, maximumFrameSize.height > 0
        else { return 1 }
        return max(
            maximumFrameSize.width / fittedFrameSize.width,
            maximumFrameSize.height / fittedFrameSize.height
        )
    }

    func constrainedFrame(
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
