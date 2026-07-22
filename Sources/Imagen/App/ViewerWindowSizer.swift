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

struct ViewerWindowZoomTransition: Equatable {
    let contentSize: CGSize
}

typealias ViewerWindowZoomHandler = (_ factor: CGFloat) -> ViewerWindowZoomTransition?

struct TextDocumentWindowScale: Equatable {
    let contentSize: CGSize
    let documentMagnification: CGFloat
    let windowMagnification: CGFloat
}

typealias TextDocumentWindowScaleHandler = (_ magnification: CGFloat) -> TextDocumentWindowScale?

@MainActor
final class ViewerWindowSizer {
    static let emptyContentSize = CGSize(width: 360, height: 360)

    private enum FitSubject: Equatable {
        case empty
        case media(URL)
        case textDocument(URL)
    }

    private struct FitRequest: Equatable {
        let subject: FitSubject
        let availableContentSize: CGSize
        let backingScale: CGFloat
    }

    private struct WindowZoomState {
        let magnification: CGFloat
        let frame: CGRect
        let anchor: CGPoint
    }

    private struct WindowZoomBounds {
        let minimumFrameSize: CGSize
        let minimumMagnification: CGFloat
        let maximumMagnification: CGFloat
    }

    private let policy: ViewerWindowSizingPolicy
    private var fittedRequest: FitRequest?
    private var fittedFrameSize: CGSize = .zero
    private var minimumContentSize: CGSize = .zero
    private var zoomState: WindowZoomState?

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
            FitRequest(
                subject: .empty,
                availableContentSize: availableContentSize,
                backingScale: display.backingScale
            ),
            contentSize: contentSize,
            minimumContentSize: contentSize,
            to: window,
            visibleFrame: display.visibleFrame
        )
    }

    @discardableResult
    func fit(
        window: NSWindow,
        assetID: URL,
        sourceGeometry: ImageSourceGeometry,
        display: ViewerDisplayContext? = nil
    ) -> CGSize? {
        guard let display = display ?? ViewerDisplayContext(window: window) else { return nil }
        let imagePointSize = sourceGeometry.naturalPointSize(backingScale: display.backingScale)
        let request = FitRequest(
            subject: .media(assetID),
            availableContentSize: window.contentRect(forFrameRect: display.visibleFrame).size,
            backingScale: display.backingScale
        )
        let contentSize = policy.fittedContentSize(
            imagePointSize: imagePointSize,
            availableContentSize: request.availableContentSize
        )
        return applyFit(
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
            availableContentSize: availableContentSize,
            backingScale: display.backingScale
        )
        let contentSize = policy.fittedTextDocumentContentSize(
            availableContentSize: availableContentSize
        )
        applyFit(
            request,
            contentSize: contentSize,
            minimumContentSize: CGSize(width: 520, height: 360),
            to: window,
            visibleFrame: display.visibleFrame
        )
    }

    @discardableResult
    private func applyFit(
        _ request: FitRequest,
        contentSize: CGSize,
        minimumContentSize: CGSize,
        to window: NSWindow,
        visibleFrame: CGRect
    ) -> CGSize {
        guard request != fittedRequest else {
            return window.contentRect(forFrameRect: window.frame).size
        }
        fittedRequest = request
        let minimumContentSize = CGSize(
            width: min(minimumContentSize.width, contentSize.width),
            height: min(minimumContentSize.height, contentSize.height)
        )
        self.minimumContentSize = minimumContentSize
        window.contentMinSize = minimumContentSize

        let fittedFrameSize = window.frameRect(
            forContentRect: CGRect(origin: .zero, size: contentSize)
        ).size
        self.fittedFrameSize = fittedFrameSize
        let fittedFrame = policy.constrainedFrame(
            size: fittedFrameSize,
            around: CGPoint(x: window.frame.midX, y: window.frame.midY),
            visibleFrame: visibleFrame
        )
        window.setFrame(fittedFrame, display: true)
        zoomState = WindowZoomState(
            magnification: 1,
            frame: window.frame,
            anchor: CGPoint(x: window.frame.midX, y: window.frame.midY)
        )
        return window.contentRect(forFrameRect: window.frame).size
    }

    func zoom(
        window: NSWindow,
        factor: CGFloat,
        display: ViewerDisplayContext? = nil
    ) -> ViewerWindowZoomTransition? {
        guard fittedRequest != nil,
              !window.styleMask.contains(.fullScreen),
              factor.isFinite, factor > 0,
              let display = display ?? ViewerDisplayContext(window: window)
        else { return nil }

        let bounds = zoomBounds(window: window, display: display)
        let pixelTolerance = 0.5 / max(display.backingScale, 1)
        let currentFrame = window.frame
        let trackedState = trackedZoomState(
            frame: currentFrame,
            pixelTolerance: pixelTolerance
        )
        let currentMagnification = constrainedMagnification(
            trackedState?.magnification ?? currentFrameMagnification(currentFrame),
            bounds: bounds
        )
        let anchor = trackedState?.anchor
            ?? CGPoint(x: currentFrame.midX, y: currentFrame.midY)
        let nextMagnification = snappedMagnification(
            min(max(currentMagnification * factor, bounds.minimumMagnification), bounds.maximumMagnification),
            minimum: bounds.minimumMagnification,
            maximum: bounds.maximumMagnification,
            backingScale: display.backingScale
        )
        guard nextMagnification != currentMagnification else { return nil }
        let targetFrame = policy.zoomedFrame(
            around: anchor,
            fittedFrameSize: fittedFrameSize,
            visibleFrame: display.visibleFrame,
            minimumFrameSize: bounds.minimumFrameSize,
            magnification: nextMagnification
        )

        window.setFrame(targetFrame, display: false)
        let actualFrame = window.frame
        zoomState = WindowZoomState(
            magnification: nextMagnification,
            frame: actualFrame,
            anchor: anchor
        )
        let contentSize = window.contentRect(forFrameRect: actualFrame).size
        return ViewerWindowZoomTransition(contentSize: contentSize)
    }

    func scaleTextDocument(
        window: NSWindow,
        magnification requestedMagnification: CGFloat,
        display: ViewerDisplayContext? = nil
    ) -> TextDocumentWindowScale? {
        guard case .textDocument = fittedRequest?.subject,
              !window.styleMask.contains(.fullScreen),
              requestedMagnification.isFinite, requestedMagnification > 0,
              let display = display ?? ViewerDisplayContext(window: window)
        else { return nil }

        let bounds = zoomBounds(window: window, display: display)
        let documentMagnification = max(requestedMagnification, bounds.minimumMagnification)
        let windowMagnification = min(documentMagnification, bounds.maximumMagnification)
        let pixelTolerance = 0.5 / max(display.backingScale, 1)
        let currentFrame = window.frame
        let trackedState = trackedZoomState(frame: currentFrame, pixelTolerance: pixelTolerance)
        let anchor = trackedState?.anchor
            ?? CGPoint(x: currentFrame.midX, y: currentFrame.midY)
        let targetFrame = policy.zoomedFrame(
            around: anchor,
            fittedFrameSize: fittedFrameSize,
            visibleFrame: display.visibleFrame,
            minimumFrameSize: bounds.minimumFrameSize,
            magnification: windowMagnification
        )

        if targetFrame != currentFrame {
            window.setFrame(targetFrame, display: false)
        }
        let actualFrame = window.frame
        zoomState = WindowZoomState(
            magnification: windowMagnification,
            frame: actualFrame,
            anchor: anchor
        )
        return TextDocumentWindowScale(
            contentSize: window.contentRect(forFrameRect: actualFrame).size,
            documentMagnification: documentMagnification,
            windowMagnification: windowMagnification
        )
    }

    private func zoomBounds(
        window: NSWindow,
        display: ViewerDisplayContext
    ) -> WindowZoomBounds {
        let minimumFrameSize = window.frameRect(
            forContentRect: CGRect(origin: .zero, size: minimumContentSize)
        ).size
        let minimumMagnification = policy.minimumMagnification(
            fittedFrameSize: fittedFrameSize,
            minimumFrameSize: minimumFrameSize
        )
        let maximumMagnification = switch fittedRequest?.subject {
        case .textDocument:
            policy.maximumContainedMagnification(
                fittedFrameSize: fittedFrameSize,
                maximumFrameSize: display.visibleFrame.size
            )
        case .empty, .media, nil:
            policy.maximumMagnification(
                fittedFrameSize: fittedFrameSize,
                maximumFrameSize: display.visibleFrame.size
            )
        }
        return WindowZoomBounds(
            minimumFrameSize: minimumFrameSize,
            minimumMagnification: minimumMagnification,
            maximumMagnification: max(minimumMagnification, maximumMagnification)
        )
    }

    private func constrainedMagnification(
        _ magnification: CGFloat,
        bounds: WindowZoomBounds
    ) -> CGFloat {
        min(
            max(magnification, bounds.minimumMagnification),
            bounds.maximumMagnification
        )
    }

    private func trackedZoomState(
        frame: CGRect,
        pixelTolerance: CGFloat
    ) -> WindowZoomState? {
        guard let zoomState,
              abs(zoomState.frame.minX - frame.minX) <= pixelTolerance,
              abs(zoomState.frame.minY - frame.minY) <= pixelTolerance,
              abs(zoomState.frame.width - frame.width) <= pixelTolerance,
              abs(zoomState.frame.height - frame.height) <= pixelTolerance
        else { return nil }
        return zoomState
    }

    private func currentFrameMagnification(_ frame: CGRect) -> CGFloat {
        guard fittedFrameSize.width > 0, fittedFrameSize.height > 0 else { return 1 }

        return max(
            frame.width / fittedFrameSize.width,
            frame.height / fittedFrameSize.height
        )
    }

    private func snappedMagnification(
        _ magnification: CGFloat,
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
}
