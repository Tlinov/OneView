import CoreGraphics

struct ViewerWindowSizingPolicy {
    static let minimumViewport = CGSize(width: 360, height: 240)
    private static let a4PortraitRatio: CGFloat = 210 / 297
    private static let preferredTextPageHeight: CGFloat = 960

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

    func fittedTextDocumentContentSize(availableContentSize: CGSize) -> CGSize {
        let preferredSize = CGSize(
            width: Self.preferredTextPageHeight * Self.a4PortraitRatio,
            height: Self.preferredTextPageHeight
        )
        let scale = min(
            1,
            max(1, availableContentSize.width) / preferredSize.width,
            max(1, availableContentSize.height) / preferredSize.height
        )
        return CGSize(
            width: preferredSize.width * scale,
            height: preferredSize.height * scale
        )
    }

    func zoomedFrame(
        around anchor: CGPoint,
        fittedFrameSize: CGSize,
        visibleFrame: CGRect,
        minimumFrameSize: CGSize,
        magnification: CGFloat
    ) -> CGRect {
        guard magnification.isFinite, magnification > 0,
              fittedFrameSize.width > 0, fittedFrameSize.height > 0,
              visibleFrame.width > 0, visibleFrame.height > 0
        else { return .zero }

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
            around: anchor,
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

    func maximumContainedMagnification(fittedFrameSize: CGSize, maximumFrameSize: CGSize) -> CGFloat {
        guard fittedFrameSize.width > 0, fittedFrameSize.height > 0,
              maximumFrameSize.width > 0, maximumFrameSize.height > 0
        else { return 1 }
        return min(
            maximumFrameSize.width / fittedFrameSize.width,
            maximumFrameSize.height / fittedFrameSize.height
        )
    }

    func constrainedFrame(
        size: CGSize,
        around anchor: CGPoint,
        visibleFrame: CGRect
    ) -> CGRect {
        let targetSize = CGSize(
            width: min(size.width, visibleFrame.width),
            height: min(size.height, visibleFrame.height)
        )
        let origin = CGPoint(
            x: min(
                max(anchor.x - targetSize.width / 2, visibleFrame.minX),
                visibleFrame.maxX - targetSize.width
            ),
            y: min(
                max(anchor.y - targetSize.height / 2, visibleFrame.minY),
                visibleFrame.maxY - targetSize.height
            )
        )
        return CGRect(origin: origin, size: targetSize)
    }
}
