import AppKit
import OneView
import OSLog
import SwiftUI

extension ViewerPresentationGeometryController {
    struct WindowMorphOperation {
        let id = UUID()
        weak var window: NSWindow?
        let interval: OSSignpostIntervalState
    }

    /// Native frame animations have one owner. A replacement starts at the
    /// reached frame; an old completion cannot finish the replacement operation.
    func stopWindowMorph() {
        guard let operation = windowMorphOperation else { return }
        windowMorphOperation = nil
        if let window = operation.window {
            let reachedFrame = window.frame
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                window.animator().setFrame(reachedFrame, display: false)
            }
        }
        PresentationInstrumentation.signposter.endInterval("WindowMorph", operation.interval)
    }

    func applyWindowFrame(
        _ proposedFrame: CGRect,
        to window: NSWindow,
        previousRequest: ViewerFitRequest?,
        intent: ViewerFitIntent
    ) -> CGSize {
        stopWindowMorph()
        let backingScale = fittedRequest?.backingScale ?? window.backingScaleFactor
        let targetFrame = policy.pixelAlignedFrame(proposedFrame, backingScale: backingScale)
        fittedFrameSize = targetFrame.size
        let shouldMorph = shouldMorphWindow(
            from: previousRequest,
            intent: intent,
            targetFrame: targetFrame,
            window: window
        )
        let achievedFrame: CGRect
        if shouldMorph {
            let duration = morphTimingPolicy.duration(from: window.frame, to: targetFrame)
            let signposter = PresentationInstrumentation.signposter
            let operation = WindowMorphOperation(
                window: window,
                interval: signposter.beginInterval("WindowMorph", id: signposter.makeSignpostID())
            )
            windowMorphOperation = operation
            NSAnimationContext.animate(.smooth(duration: duration)) {
                window.animator().setFrame(targetFrame, display: true)
            } completion: { [weak self] in
                guard let self, windowMorphOperation?.id == operation.id else { return }
                windowMorphOperation = nil
                // AppKit rounds intermediate spring frames to whole points.
                // Finish at the pixel-aligned target, then track the attained frame.
                if window.frame != targetFrame {
                    window.setFrame(targetFrame, display: true)
                }
                let attainedFrame = window.frame
                fittedFrameSize = attainedFrame.size
                zoomState = ViewerWindowZoomState(
                    magnification: 1,
                    frame: attainedFrame,
                    anchor: CGPoint(x: attainedFrame.midX, y: attainedFrame.midY)
                )
                signposter.endInterval("WindowMorph", operation.interval)
            }
            achievedFrame = targetFrame
        } else {
            if window.frame != targetFrame {
                window.setFrame(targetFrame, display: window.isVisible)
            }
            achievedFrame = window.frame
        }
        zoomState = ViewerWindowZoomState(
            magnification: 1,
            frame: achievedFrame,
            anchor: CGPoint(x: achievedFrame.midX, y: achievedFrame.midY)
        )
        return window.contentRect(forFrameRect: achievedFrame).size
    }

    private func shouldMorphWindow(
        from previousRequest: ViewerFitRequest?,
        intent: ViewerFitIntent,
        targetFrame: CGRect,
        window: NSWindow
    ) -> Bool {
        guard intent == .visibleImageChange,
              preferences.windowBrowsingBehavior == .fitEachFile,
              let previousRequest,
              let request = fittedRequest,
              case let .mediaSession(previousSessionID) = previousRequest.subject,
              case let .mediaSession(nextSessionID) = request.subject,
              previousSessionID != nextSessionID,
              window.isVisible,
              !window.isMiniaturized,
              window.screen != nil,
              !window.styleMask.contains(.fullScreen),
              !shouldReduceMotion()
        else { return false }
        let tolerance = 0.5 / max(request.backingScale, 1)
        return !framesMatch(window.frame, targetFrame, tolerance: tolerance)
    }
}
