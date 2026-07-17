import AppKit

struct ViewerDisplayContext: Equatable {
    let visibleFrame: CGRect
    let backingScale: CGFloat

    init(visibleFrame: CGRect, backingScale: CGFloat) {
        self.visibleFrame = visibleFrame
        self.backingScale = backingScale
    }

    @MainActor
    init?(window: NSWindow) {
        guard let screen = window.screen ?? NSScreen.main else { return nil }
        visibleFrame = screen.visibleFrame
        backingScale = screen.backingScaleFactor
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

    func fit(
        window: NSWindow,
        assetID: URL,
        imagePixelSize: CGSize,
        display: ViewerDisplayContext? = nil
    ) {
        guard let display = display ?? ViewerDisplayContext(window: window) else { return }
        let request = FitRequest(
            assetID: assetID,
            imagePixelSize: imagePixelSize,
            backingScale: display.backingScale,
            availableContentSize: window.contentRect(forFrameRect: display.visibleFrame).size
        )
        guard request != fittedRequest else { return }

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

        let fittedFrameSize = window.frameRect(
            forContentRect: CGRect(origin: .zero, size: contentSize)
        ).size
        self.fittedFrameSize = fittedFrameSize
        windowMagnification = 1
        let fittedFrame = policy.constrainedFrame(
            size: fittedFrameSize,
            around: window.frame,
            visibleFrame: display.visibleFrame
        )
        window.setFrame(fittedFrame, display: true, animate: window.isVisible && isSubsequentFit)
    }

    func zoom(
        window: NSWindow,
        factor: CGFloat,
        display: ViewerDisplayContext? = nil
    ) -> Bool {
        guard fittedRequest != nil,
              factor.isFinite, factor > 0,
              let display = display ?? ViewerDisplayContext(window: window)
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
            visibleFrame: display.visibleFrame,
            minimumFrameSize: minimumFrameSize,
            magnification: nextMagnification
        )
        guard targetFrame != window.frame else { return false }

        windowMagnification = nextMagnification
        window.setFrame(targetFrame, display: true)
        return true
    }
}
