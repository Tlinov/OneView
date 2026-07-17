import AppKit

struct ViewerWindowLayout: Equatable {
    let contentSize: CGSize
    let imageViewportSize: CGSize
}

struct ViewerWindowZoomLayout: Equatable {
    let layout: ViewerWindowLayout
    let remainingCanvasFactor: CGFloat?
}

struct WindowZoomResult: Equatable {
    let resizedWindow: Bool
    let canvasFactor: CGFloat?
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
        return layout(
            naturalSize: naturalSize,
            preferredScale: 1,
            visibleScreenSize: visibleScreenSize
        )
    }

    func zoom(
        visibleScreenSize: CGSize,
        currentContentSize: CGSize,
        factor: CGFloat
    ) -> ViewerWindowZoomLayout {
        let maximumViewport = maximumViewport(visibleScreenSize: visibleScreenSize)
        let minimumViewport = CGSize(
            width: min(Self.minimumViewport.width, maximumViewport.width),
            height: min(Self.minimumViewport.height, maximumViewport.height)
        )
        let currentViewport = CGSize(
            width: currentContentSize.width,
            height: max(1, currentContentSize.height - Self.chromeHeight)
        )
        let scale = max(factor, 0.01)
        let viewport = CGSize(
            width: floor(min(max(currentViewport.width * scale, minimumViewport.width), maximumViewport.width)),
            height: floor(min(max(currentViewport.height * scale, minimumViewport.height), maximumViewport.height))
        )
        let layout = ViewerWindowLayout(
            contentSize: CGSize(
                width: viewport.width,
                height: viewport.height + Self.chromeHeight
            ),
            imageViewportSize: viewport
        )
        return ViewerWindowZoomLayout(
            layout: layout,
            remainingCanvasFactor: remainingCanvasFactor(
                requestedFactor: scale,
                currentViewport: currentViewport,
                minimumViewport: minimumViewport,
                maximumViewport: maximumViewport
            )
        )
    }

    private func layout(
        naturalSize: CGSize,
        preferredScale: CGFloat,
        visibleScreenSize: CGSize
    ) -> ViewerWindowLayout {
        guard naturalSize.width > 0, naturalSize.height > 0 else {
            return fallbackLayout
        }

        let maximumViewport = maximumViewport(visibleScreenSize: visibleScreenSize)
        let minimumScale = max(
            Self.minimumViewport.width / naturalSize.width,
            Self.minimumViewport.height / naturalSize.height
        )
        let maximumScale = min(
            maximumViewport.width / naturalSize.width,
            maximumViewport.height / naturalSize.height
        )
        let lowerScale = min(minimumScale, maximumScale)
        let scale = min(max(preferredScale, lowerScale), maximumScale)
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

    private func maximumViewport(visibleScreenSize: CGSize) -> CGSize {
        CGSize(
            width: max(1, visibleScreenSize.width - Self.screenInset * 2),
            height: max(1, visibleScreenSize.height - Self.screenInset * 2 - Self.chromeHeight)
        )
    }

    private func remainingCanvasFactor(
        requestedFactor: CGFloat,
        currentViewport: CGSize,
        minimumViewport: CGSize,
        maximumViewport: CGSize
    ) -> CGFloat? {
        let boundaryFactor: CGFloat
        if requestedFactor > 1 {
            boundaryFactor = max(
                1,
                maximumViewport.width / max(currentViewport.width, 1),
                maximumViewport.height / max(currentViewport.height, 1)
            )
            guard requestedFactor > boundaryFactor else { return nil }
        } else if requestedFactor < 1 {
            boundaryFactor = min(
                1,
                minimumViewport.width / max(currentViewport.width, 1),
                minimumViewport.height / max(currentViewport.height, 1)
            )
            guard requestedFactor < boundaryFactor else { return nil }
        } else {
            return nil
        }

        let remainingFactor = requestedFactor / boundaryFactor
        return abs(remainingFactor - 1) > 0.0001 ? remainingFactor : nil
    }

    private var fallbackLayout: ViewerWindowLayout {
        ViewerWindowLayout(
            contentSize: CGSize(
                width: Self.minimumViewport.width,
                height: Self.minimumViewport.height + Self.chromeHeight
            ),
            imageViewportSize: Self.minimumViewport
        )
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

    func zoom(window: NSWindow, factor: CGFloat) -> WindowZoomResult {
        guard fittedRequest != nil, let screen = window.screen ?? NSScreen.main else {
            return WindowZoomResult(resizedWindow: false, canvasFactor: factor)
        }
        let currentContentSize = window.contentView?.bounds.size ?? window.contentLayoutRect.size
        let zoom = policy.zoom(
            visibleScreenSize: screen.visibleFrame.size,
            currentContentSize: currentContentSize,
            factor: factor
        )
        let didResize = differs(zoom.layout.contentSize, from: currentContentSize)
        guard didResize else {
            return WindowZoomResult(
                resizedWindow: false,
                canvasFactor: zoom.remainingCanvasFactor
            )
        }

        let contentRect = CGRect(origin: .zero, size: zoom.layout.contentSize)
        let frameSize = window.frameRect(forContentRect: contentRect).size
        let targetFrame = centeredFrame(
            size: frameSize,
            around: window.frame,
            constrainedTo: screen.visibleFrame
        )
        window.setFrame(targetFrame, display: true)
        return WindowZoomResult(
            resizedWindow: true,
            canvasFactor: zoom.remainingCanvasFactor
        )
    }

    private func differs(_ lhs: CGSize, from rhs: CGSize) -> Bool {
        abs(lhs.width - rhs.width) > 0.5 || abs(lhs.height - rhs.height) > 0.5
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
