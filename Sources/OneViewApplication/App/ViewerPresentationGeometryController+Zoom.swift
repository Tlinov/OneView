import AppKit
import OneView

private struct ViewerWindowScaleContext {
    let display: ViewerDisplayContext
    let bounds: ViewerWindowZoomBounds
    let currentFrame: CGRect
    let currentMagnification: CGFloat
    let anchor: CGPoint
}

extension ViewerPresentationGeometryController {
    func planWindowZoom(
        window: NSWindow,
        factor: CGFloat,
        display: ViewerDisplayContext? = nil
    ) -> ViewerWindowZoomPlan? {
        guard factor.isFinite, factor > 0,
              let context = windowScaleContext(window: window, display: display)
        else { return nil }
        return makeWindowScalePlan(
            window: window,
            requestedMagnification: context.currentMagnification * factor,
            context: context
        )
    }

    func planWindowScale(
        window: NSWindow,
        magnification: CGFloat,
        display: ViewerDisplayContext? = nil
    ) -> ViewerWindowZoomPlan? {
        guard let context = windowScaleContext(window: window, display: display) else {
            return nil
        }
        return makeWindowScalePlan(
            window: window,
            requestedMagnification: magnification,
            context: context
        )
    }

    func resolveWindowMagnification(
        window: NSWindow,
        requestedMagnification: CGFloat,
        display: ViewerDisplayContext? = nil
    ) -> CGFloat? {
        guard let context = windowScaleContext(window: window, display: display) else {
            return nil
        }
        return resolvedWindowMagnification(requestedMagnification, context: context)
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

    private func windowScaleContext(
        window: NSWindow,
        display requestedDisplay: ViewerDisplayContext?
    ) -> ViewerWindowScaleContext? {
        guard preferences.zoomBehavior == .windowThenCanvas,
              fittedRequest != nil,
              !window.styleMask.contains(.fullScreen),
              let display = requestedDisplay
              ?? fittedDisplayContext
              ?? ViewerDisplayContext(window: window)
        else { return nil }
        let bounds = zoomBounds(window: window, display: display)
        let currentFrame = window.frame
        let pixelTolerance = 0.5 / max(display.backingScale, 1)
        let trackedState = trackedZoomState(frame: currentFrame, pixelTolerance: pixelTolerance)
        let currentMagnification = constrainedMagnification(
            trackedState?.magnification ?? currentFrameMagnification(currentFrame),
            bounds: bounds
        )
        return ViewerWindowScaleContext(
            display: display,
            bounds: bounds,
            currentFrame: currentFrame,
            currentMagnification: currentMagnification,
            anchor: trackedState?.anchor ?? CGPoint(x: currentFrame.midX, y: currentFrame.midY)
        )
    }

    private func resolvedWindowMagnification(
        _ requestedMagnification: CGFloat,
        context: ViewerWindowScaleContext
    ) -> CGFloat? {
        guard requestedMagnification.isFinite, requestedMagnification > 0 else { return nil }
        return policy.snappedMagnification(
            constrainedMagnification(requestedMagnification, bounds: context.bounds),
            fittedFrameSize: fittedFrameSize,
            minimum: context.bounds.minimumMagnification,
            maximum: context.bounds.maximumMagnification,
            backingScale: context.display.backingScale
        )
    }

    private func makeWindowScalePlan(
        window: NSWindow,
        requestedMagnification: CGFloat,
        context: ViewerWindowScaleContext
    ) -> ViewerWindowZoomPlan? {
        guard let nextMagnification = resolvedWindowMagnification(
            requestedMagnification,
            context: context
        ), nextMagnification != context.currentMagnification
        else { return nil }
        let targetFrame = policy.pixelAlignedFrame(
            policy.zoomedFrame(
                around: context.anchor,
                fittedFrameSize: fittedFrameSize,
                visibleFrame: context.display.visibleFrame,
                minimumFrameSize: context.bounds.minimumFrameSize,
                magnification: nextMagnification
            ),
            backingScale: context.display.backingScale
        )
        return ViewerWindowZoomPlan(
            sourceFrame: context.currentFrame,
            targetFrame: targetFrame,
            contentSize: window.contentRect(forFrameRect: targetFrame).size,
            magnification: nextMagnification,
            anchor: context.anchor,
            backingScale: context.display.backingScale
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
        let maximumMagnification = policy.maximumMagnification(
            fittedFrameSize: fittedFrameSize,
            maximumFrameSize: display.visibleFrame.size
        )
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
