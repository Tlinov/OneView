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
    static let emptyContentSize = CGSize(width: 360, height: 360)

    private enum FitSubject: Equatable {
        case empty
        case media(MediaPresentationID, CGSize)
        case textDocument(URL)
    }

    private struct FitRequest: Equatable {
        let subject: FitSubject
        let availableContentSize: CGSize
    }

    private let policy: ViewerWindowSizingPolicy
    private var fittedRequest: FitRequest?
    private var fittedFrameSize: CGSize = .zero

    init(policy: ViewerWindowSizingPolicy = ViewerWindowSizingPolicy()) {
        self.policy = policy
    }

    func fitEmpty(
        window: NSWindow,
        display: ViewerDisplayContext? = nil
    ) {
        guard let display = display ?? ViewerDisplayContext(window: window) else { return }
        let availableContentSize = window.contentRect(forFrameRect: display.visibleFrame).size
        let contentSize = CGSize(
            width: min(Self.emptyContentSize.width, availableContentSize.width),
            height: min(Self.emptyContentSize.height, availableContentSize.height)
        )
        applyFit(
            FitRequest(subject: .empty, availableContentSize: availableContentSize),
            contentSize: contentSize,
            minimumContentSize: contentSize,
            to: window,
            visibleFrame: display.visibleFrame
        )
    }

    func fit(
        window: NSWindow,
        presentationID: MediaPresentationID,
        sourceGeometry: ImageSourceGeometry,
        display: ViewerDisplayContext? = nil
    ) {
        guard let display = display ?? ViewerDisplayContext(window: window) else { return }
        let imagePointSize = sourceGeometry.naturalPointSize(backingScale: display.backingScale)
        let request = FitRequest(
            subject: .media(presentationID, imagePointSize),
            availableContentSize: window.contentRect(forFrameRect: display.visibleFrame).size
        )
        let contentSize = policy.fittedContentSize(
            imagePointSize: imagePointSize,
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
              !window.styleMask.contains(.fullScreen),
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
        let currentMagnification = min(
            max(currentFrameMagnification(window.frame), minimumMagnification),
            maximumMagnification
        )
        let nextMagnification = min(
            max(currentMagnification * factor, minimumMagnification),
            maximumMagnification
        )
        let targetFrame = policy.zoomedFrame(
            currentFrame: window.frame,
            fittedFrameSize: fittedFrameSize,
            visibleFrame: display.visibleFrame,
            minimumFrameSize: minimumFrameSize,
            magnification: nextMagnification
        )
        let pixelTolerance = 0.5 / max(display.backingScale, 1)
        guard abs(targetFrame.width - window.frame.width) > pixelTolerance
            || abs(targetFrame.height - window.frame.height) > pixelTolerance
        else { return false }

        window.setFrame(targetFrame, display: true)
        return true
    }

    private func currentFrameMagnification(_ frame: CGRect) -> CGFloat {
        guard fittedFrameSize.width > 0, fittedFrameSize.height > 0 else {
            return 1
        }

        return max(
            frame.width / fittedFrameSize.width,
            frame.height / fittedFrameSize.height
        )
    }
}
