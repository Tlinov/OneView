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
    private enum FitSubject: Equatable {
        case media(MediaPresentationID, CGSize)
        case textDocument(URL)
    }

    private struct FitRequest: Equatable {
        let subject: FitSubject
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
        presentationID: MediaPresentationID,
        imagePixelSize: CGSize,
        display: ViewerDisplayContext? = nil
    ) {
        guard let display = display ?? ViewerDisplayContext(window: window) else { return }
        let request = FitRequest(
            subject: .media(presentationID, imagePixelSize),
            backingScale: display.backingScale,
            availableContentSize: window.contentRect(forFrameRect: display.visibleFrame).size
        )
        let contentSize = policy.fittedContentSize(
            imagePixelSize: imagePixelSize,
            backingScale: request.backingScale,
            availableContentSize: request.availableContentSize
        )
        applyFit(
            request,
            contentSize: contentSize,
            minimumContentSize: ViewerWindowSizingPolicy.minimumViewport,
            to: window,
            visibleFrame: display.visibleFrame
        )
    }

    func fitTextDocument(
        window: NSWindow,
        assetID: URL,
        display: ViewerDisplayContext? = nil
    ) {
        guard let display = display ?? ViewerDisplayContext(window: window) else { return }
        let availableContentSize = window.contentRect(forFrameRect: display.visibleFrame).size
        let request = FitRequest(
            subject: .textDocument(assetID),
            backingScale: display.backingScale,
            availableContentSize: availableContentSize
        )
        let contentSize = CGSize(
            width: min(960, availableContentSize.width),
            height: min(760, availableContentSize.height)
        )
        applyFit(
            request,
            contentSize: contentSize,
            minimumContentSize: CGSize(width: 520, height: 360),
            to: window,
            visibleFrame: display.visibleFrame
        )
    }

    private func applyFit(
        _ request: FitRequest,
        contentSize: CGSize,
        minimumContentSize: CGSize,
        to window: NSWindow,
        visibleFrame: CGRect
    ) {
        guard request != fittedRequest else { return }
        fittedRequest = request
        window.contentMinSize = CGSize(
            width: min(minimumContentSize.width, contentSize.width),
            height: min(minimumContentSize.height, contentSize.height)
        )

        let fittedFrameSize = window.frameRect(
            forContentRect: CGRect(origin: .zero, size: contentSize)
        ).size
        self.fittedFrameSize = fittedFrameSize
        windowMagnification = 1
        let fittedFrame = policy.constrainedFrame(
            size: fittedFrameSize,
            around: window.frame,
            visibleFrame: visibleFrame
        )
        window.setFrame(fittedFrame, display: true)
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
        let minimumMagnification = policy.minimumMagnification(
            fittedFrameSize: fittedFrameSize,
            minimumFrameSize: minimumFrameSize
        )
        let maximumMagnification = max(
            minimumMagnification,
            policy.maximumMagnification(
                fittedFrameSize: fittedFrameSize,
                maximumFrameSize: display.visibleFrame.size
            )
        )
        let nextMagnification = min(
            max(windowMagnification * factor, minimumMagnification),
            maximumMagnification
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
