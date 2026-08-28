import AppKit
import OneView

private struct TextDocumentWindowTarget {
    let frame: CGRect
    let magnification: CGFloat
    let appKitOwnsFrame: Bool
}

extension ViewerPresentationGeometryController {
    func planWindowZoom(
        window: NSWindow,
        factor: CGFloat,
        display: ViewerDisplayContext? = nil
    ) -> ViewerWindowZoomPlan? {
        guard preferences.zoomBehavior == .windowThenCanvas,
              fittedRequest != nil,
              !window.styleMask.contains(.fullScreen),
              factor.isFinite, factor > 0,
              let display = display ?? fittedDisplayContext ?? ViewerDisplayContext(window: window)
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
        let nextMagnification = policy.snappedMagnification(
            min(max(currentMagnification * factor, bounds.minimumMagnification), bounds.maximumMagnification),
            fittedFrameSize: fittedFrameSize,
            minimum: bounds.minimumMagnification,
            maximum: bounds.maximumMagnification,
            backingScale: display.backingScale
        )
        guard nextMagnification != currentMagnification else { return nil }
        let targetFrame = policy.pixelAlignedFrame(
            policy.zoomedFrame(
                around: anchor,
                fittedFrameSize: fittedFrameSize,
                visibleFrame: display.visibleFrame,
                minimumFrameSize: bounds.minimumFrameSize,
                magnification: nextMagnification
            ),
            backingScale: display.backingScale
        )

        return ViewerWindowZoomPlan(
            sourceFrame: currentFrame,
            targetFrame: targetFrame,
            contentSize: window.contentRect(forFrameRect: targetFrame).size,
            magnification: nextMagnification,
            anchor: anchor,
            backingScale: display.backingScale
        )
    }

    func commitWindowZoom(
        window: NSWindow,
        plan: ViewerWindowZoomPlan
    ) -> ViewerWindowZoomTransition? {
        guard preferences.zoomBehavior == .windowThenCanvas,
              fittedRequest != nil,
              !window.styleMask.contains(.fullScreen)
        else { return nil }
        let pixelTolerance = 0.5 / max(plan.backingScale, 1)
        guard framesMatch(window.frame, plan.sourceFrame, tolerance: pixelTolerance) else {
            return nil
        }
        if plan.targetFrame != plan.sourceFrame {
            window.setFrame(plan.targetFrame, display: false)
        }
        let actualFrame = window.frame
        zoomState = ViewerWindowZoomState(
            magnification: plan.magnification,
            frame: actualFrame,
            anchor: plan.anchor
        )
        let contentSize = window.contentRect(forFrameRect: actualFrame).size
        return ViewerWindowZoomTransition(contentSize: contentSize)
    }

    func planTextDocumentScale(
        window: NSWindow,
        magnification requestedMagnification: CGFloat,
        viewportAnchor: CGPoint = CGPoint(x: 0.5, y: 0.5),
        screenAnchor requestedScreenAnchor: CGPoint? = nil,
        viewportInsets: TextDocumentViewportInsets = .zero,
        display: ViewerDisplayContext? = nil
    ) -> TextDocumentWindowScalePlan? {
        guard let context = textDocumentScaleContext(
            window: window,
            requestedMagnification: requestedMagnification,
            display: display
        ) else { return nil }

        let display = context.display
        let bounds = context.bounds
        let documentMagnification = max(
            requestedMagnification,
            bounds.minimumMagnification
        )
        let windowMagnification = min(
            documentMagnification,
            bounds.maximumMagnification
        )
        let pixelTolerance = 0.5 / max(display.backingScale, 1)
        let currentFrame = window.frame
        let trackedState = trackedZoomState(frame: currentFrame, pixelTolerance: pixelTolerance)
        let anchor = requestedScreenAnchor
            ?? trackedState?.anchor
            ?? CGPoint(x: currentFrame.midX, y: currentFrame.midY)
        let request = TextDocumentWindowScaleRequest(
            magnification: windowMagnification,
            viewportAnchor: viewportAnchor,
            screenAnchor: requestedScreenAnchor,
            viewportInsets: viewportInsets
        )
        let target = textDocumentWindowTarget(
            window: window,
            request: request,
            anchor: anchor,
            bounds: bounds,
            display: display
        )

        return TextDocumentWindowScalePlan(
            sourceFrame: currentFrame,
            targetFrame: target.frame,
            contentSize: window.contentRect(forFrameRect: target.frame).size,
            documentMagnification: documentMagnification,
            windowMagnification: target.magnification,
            anchor: anchor,
            appKitOwnsWindowFrame: target.appKitOwnsFrame
        )
    }

    func commitTextDocumentScale(
        window: NSWindow,
        plan: TextDocumentWindowScalePlan,
        display: ViewerDisplayContext? = nil
    ) -> TextDocumentWindowScale? {
        guard preferences.zoomBehavior == .windowThenCanvas,
              fittedRequest?.subject.isTextDocument == true,
              let display = display ?? fittedDisplayContext ?? ViewerDisplayContext(window: window)
        else { return nil }

        let pixelTolerance = 0.5 / max(display.backingScale, 1)
        guard framesMatch(window.frame, plan.sourceFrame, tolerance: pixelTolerance) else {
            return nil
        }
        let isFullScreen = window.styleMask.contains(.fullScreen)
        guard isFullScreen == plan.appKitOwnsWindowFrame else { return nil }
        if !isFullScreen {
            if plan.targetFrame != plan.sourceFrame {
                window.setFrame(plan.targetFrame, display: false)
            }
            zoomState = ViewerWindowZoomState(
                magnification: plan.windowMagnification,
                frame: window.frame,
                anchor: plan.anchor
            )
        }
        let actualFrame = window.frame
        return TextDocumentWindowScale(
            contentSize: window.contentRect(forFrameRect: actualFrame).size,
            documentMagnification: plan.documentMagnification,
            windowMagnification: plan.windowMagnification
        )
    }

    func resolveTextDocumentMagnification(
        window: NSWindow,
        requestedMagnification: CGFloat,
        display: ViewerDisplayContext? = nil
    ) -> CGFloat? {
        guard let context = textDocumentScaleContext(
            window: window,
            requestedMagnification: requestedMagnification,
            display: display
        ) else { return nil }
        return max(requestedMagnification, context.bounds.minimumMagnification)
    }

    private func textDocumentScaleContext(
        window: NSWindow,
        requestedMagnification: CGFloat,
        display: ViewerDisplayContext?
    ) -> (display: ViewerDisplayContext, bounds: ViewerWindowZoomBounds)? {
        guard preferences.zoomBehavior == .windowThenCanvas,
              fittedRequest?.subject.isTextDocument == true,
              requestedMagnification.isFinite, requestedMagnification > 0,
              let display = display ?? fittedDisplayContext ?? ViewerDisplayContext(window: window)
        else { return nil }
        return (display, zoomBounds(window: window, display: display))
    }

    private func textDocumentWindowTarget(
        window: NSWindow,
        request: TextDocumentWindowScaleRequest,
        anchor: CGPoint,
        bounds: ViewerWindowZoomBounds,
        display: ViewerDisplayContext
    ) -> TextDocumentWindowTarget {
        if window.styleMask.contains(.fullScreen) {
            return TextDocumentWindowTarget(
                frame: window.frame,
                magnification: constrainedMagnification(
                    zoomState?.magnification ?? 1,
                    bounds: bounds
                ),
                appKitOwnsFrame: true
            )
        }
        if request.screenAnchor != nil {
            let frame = policy.zoomedFrame(
                for: request,
                fittedFrameSize: fittedFrameSize,
                visibleFrame: display.visibleFrame,
                minimumFrameSize: bounds.minimumFrameSize
            )
            return TextDocumentWindowTarget(
                frame: frame,
                magnification: min(
                    frame.width / fittedFrameSize.width,
                    frame.height / fittedFrameSize.height
                ),
                appKitOwnsFrame: false
            )
        }
        return TextDocumentWindowTarget(
            frame: policy.zoomedFrame(
                around: anchor,
                fittedFrameSize: fittedFrameSize,
                visibleFrame: display.visibleFrame,
                minimumFrameSize: bounds.minimumFrameSize,
                magnification: request.magnification
            ),
            magnification: request.magnification,
            appKitOwnsFrame: false
        )
    }

    private func zoomBounds(
        window: NSWindow,
        display: ViewerDisplayContext
    ) -> ViewerWindowZoomBounds {
        let minimumFrameSize = window.frameRect(
            forContentRect: CGRect(origin: .zero, size: minimumContentSize)
        ).size
        let minimumMagnification = policy.minimumMagnification(
            fittedFrameSize: fittedFrameSize,
            minimumFrameSize: minimumFrameSize
        )
        let maximumMagnification = switch fittedRequest?.subject {
        case .textDocumentURL, .textDocumentSession:
            policy.maximumContainedMagnification(
                fittedFrameSize: fittedFrameSize,
                maximumFrameSize: display.visibleFrame.size
            )
        case .empty, .failureURL, .failureSession, .mediaURL, .mediaSession, nil:
            policy.maximumMagnification(
                fittedFrameSize: fittedFrameSize,
                maximumFrameSize: display.visibleFrame.size
            )
        }
        return ViewerWindowZoomBounds(
            minimumFrameSize: minimumFrameSize,
            minimumMagnification: minimumMagnification,
            maximumMagnification: max(minimumMagnification, maximumMagnification)
        )
    }

    private func constrainedMagnification(
        _ magnification: CGFloat,
        bounds: ViewerWindowZoomBounds
    ) -> CGFloat {
        min(
            max(magnification, bounds.minimumMagnification),
            bounds.maximumMagnification
        )
    }

    private func trackedZoomState(
        frame: CGRect,
        pixelTolerance: CGFloat
    ) -> ViewerWindowZoomState? {
        guard let zoomState,
              abs(zoomState.frame.minX - frame.minX) <= pixelTolerance,
              abs(zoomState.frame.minY - frame.minY) <= pixelTolerance,
              abs(zoomState.frame.width - frame.width) <= pixelTolerance,
              abs(zoomState.frame.height - frame.height) <= pixelTolerance
        else { return nil }
        return zoomState
    }

    func framesMatch(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat) -> Bool {
        abs(lhs.minX - rhs.minX) <= tolerance
            && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }

    private func currentFrameMagnification(_ frame: CGRect) -> CGFloat {
        guard fittedFrameSize.width > 0, fittedFrameSize.height > 0 else { return 1 }

        return max(
            frame.width / fittedFrameSize.width,
            frame.height / fittedFrameSize.height
        )
    }

    func noteManualResize(of window: NSWindow) {
        guard fittedRequest != nil, !window.styleMask.contains(.fullScreen) else { return }
        fittedFrameSize = window.frame.size
        zoomState = ViewerWindowZoomState(
            magnification: 1,
            frame: window.frame,
            anchor: CGPoint(x: window.frame.midX, y: window.frame.midY)
        )
    }
}
