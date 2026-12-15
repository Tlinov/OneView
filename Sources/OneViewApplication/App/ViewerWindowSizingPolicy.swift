import CoreGraphics
import OneView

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

    func fittedTextDocumentContentSize(
        availableContentSize: CGSize,
        viewMode: TextDocumentViewMode = .automatic,
        sourceWindowSize: CGSize? = nil
    ) -> CGSize {
        if viewMode == .source {
            // About 96 monospaced columns at 15 pt, including space for line numbers.
            let size = sourceWindowSize ?? CGSize(width: 944, height: Self.preferredTextPageHeight)
            return CGSize(
                width: min(size.width, max(1, availableContentSize.width)),
                height: min(size.height, max(1, availableContentSize.height))
            )
        }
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
        let minimumWindowMagnification = minimumMagnification(
            fittedFrameSize: fittedFrameSize,
            minimumFrameSize: CGSize(width: minimumWidth, height: minimumHeight)
        )
        let effectiveMagnification = max(magnification, minimumWindowMagnification)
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

    func constrainedFrame(
        size: CGSize,
        around anchor: CGPoint,
        visibleFrame: CGRect
    ) -> CGRect {
        let targetSize = CGSize(
            width: min(size.width, visibleFrame.width),
            height: min(size.height, visibleFrame.height)
        )
        return constrainedFrame(
            CGRect(
                origin: CGPoint(x: anchor.x - targetSize.width / 2, y: anchor.y - targetSize.height / 2),
                size: targetSize
            ),
            visibleFrame: visibleFrame
        )
    }

    func pixelAlignedFrame(_ frame: CGRect, backingScale: CGFloat) -> CGRect {
        let scale = max(backingScale, 1)
        let minX = (frame.minX * scale).rounded() / scale
        let minY = (frame.minY * scale).rounded() / scale
        let maxX = (frame.maxX * scale).rounded() / scale
        let maxY = (frame.maxY * scale).rounded() / scale
        return CGRect(
            x: minX,
            y: minY,
            width: max(maxX - minX, 1 / scale),
            height: max(maxY - minY, 1 / scale)
        )
    }

    func snappedMagnification(
        _ magnification: CGFloat,
        fittedFrameSize: CGSize,
        minimum: CGFloat,
        maximum: CGFloat,
        backingScale: CGFloat
    ) -> CGFloat {
        let referenceLength = max(
            min(fittedFrameSize.width, fittedFrameSize.height) * max(backingScale, 1),
            1
        )
        let tolerance = 1 / referenceLength
        if abs(magnification - minimum) <= tolerance { return minimum }
        if abs(magnification - 1) <= tolerance { return 1 }
        if abs(magnification - maximum) <= tolerance { return maximum }
        return magnification
    }

    func constrainedFrame(_ frame: CGRect, visibleFrame: CGRect) -> CGRect {
        let origin = CGPoint(
            x: min(
                max(frame.minX, visibleFrame.minX),
                visibleFrame.maxX - frame.width
            ),
            y: min(
                max(frame.minY, visibleFrame.minY),
                visibleFrame.maxY - frame.height
            )
        )
        return CGRect(origin: origin, size: frame.size)
    }
}
