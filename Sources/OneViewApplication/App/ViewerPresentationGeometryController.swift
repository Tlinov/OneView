import AppKit
import OneView
import SwiftUI

@MainActor
final class ViewerPresentationGeometryController {
    static let emptyContentSize = CGSize(width: 360, height: 360)

    private let policy: ViewerWindowSizingPolicy
    private let morphTimingPolicy: ViewerWindowMorphTimingPolicy
    private let preferences: OneViewPreferences
    private let shouldReduceMotion: () -> Bool
    private(set) weak var window: NSWindow?
    private var fittedRequest: ViewerFitRequest?
    private var activeBrowsingSessionID: UUID?
    private var fittedFrameSize: CGSize = .zero
    private var minimumContentSize: CGSize = .zero
    private var fittedDisplayContext: ViewerDisplayContext?
    private var zoomState: ViewerWindowZoomState?

    init(
        preferences: OneViewPreferences = OneViewPreferences(),
        policy: ViewerWindowSizingPolicy = ViewerWindowSizingPolicy(),
        morphTimingPolicy: ViewerWindowMorphTimingPolicy = ViewerWindowMorphTimingPolicy(),
        shouldReduceMotion: @escaping () -> Bool = {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }
    ) {
        self.preferences = preferences
        self.policy = policy
        self.morphTimingPolicy = morphTimingPolicy
        self.shouldReduceMotion = shouldReduceMotion
    }

    func attach(to window: NSWindow) {
        self.window = window
    }

    func fitPresentedImage(
        _ presentationID: MediaPresentationID,
        sourceGeometry: ImageSourceGeometry,
        browsingSessionID: UUID
    ) -> CGSize? {
        guard let window else { return nil }
        return fit(
            window: window,
            request: ViewerMediaFitRequest(
                assetID: presentationID.assetID,
                presentationSessionID: presentationID.presentationSessionID,
                browsingSessionID: browsingSessionID,
                sourceGeometry: sourceGeometry,
                display: nil,
                force: false,
                intent: .visibleImageChange
            )
        )
    }
}

extension ViewerPresentationGeometryController {
    func fitEmpty(
        window: NSWindow,
        display: ViewerDisplayContext? = nil,
        force: Bool = false
    ) {
        let display = placeholderDisplay(for: window, explicit: display)
        let availableContentSize = window.contentRect(forFrameRect: display.visibleFrame).size
        let contentSize = CGSize(
            width: min(Self.emptyContentSize.width, availableContentSize.width),
            height: min(Self.emptyContentSize.height, availableContentSize.height)
        )
        applyFit(
            ViewerFitRequest(
                subject: .empty,
                availableContentSize: availableContentSize,
                backingScale: display.backingScale
            ),
            geometry: ViewerFitGeometry(
                contentSize: contentSize,
                minimumContentSize: contentSize,
                visibleFrame: display.visibleFrame
            ),
            to: window,
            force: force
        )
    }

    @discardableResult
    func fit(
        window: NSWindow,
        assetID: URL,
        presentationSessionID: UUID? = nil,
        browsingSessionID: UUID? = nil,
        sourceGeometry: ImageSourceGeometry,
        display: ViewerDisplayContext? = nil,
        force: Bool = false
    ) -> CGSize? {
        fit(
            window: window,
            request: ViewerMediaFitRequest(
                assetID: assetID,
                presentationSessionID: presentationSessionID,
                browsingSessionID: browsingSessionID,
                sourceGeometry: sourceGeometry,
                display: display,
                force: force,
                intent: .immediate
            )
        )
    }

    @discardableResult
    private func fit(
        window: NSWindow,
        request mediaRequest: ViewerMediaFitRequest
    ) -> CGSize? {
        guard let display = mediaRequest.display ?? ViewerDisplayContext(window: window) else { return nil }
        let imagePointSize = mediaRequest.sourceGeometry.naturalPointSize(
            backingScale: display.backingScale
        )
        let request = ViewerFitRequest(
            subject: mediaRequest.presentationSessionID.map(ViewerFitSubject.mediaSession)
                ?? .mediaURL(mediaRequest.assetID),
            availableContentSize: window.contentRect(forFrameRect: display.visibleFrame).size,
            backingScale: display.backingScale
        )
        let contentSize = policy.fittedContentSize(
            imagePointSize: imagePointSize,
            availableContentSize: request.availableContentSize
        )
        return applyFit(
            request,
            geometry: ViewerFitGeometry(
                contentSize: contentSize,
                minimumContentSize: ViewerWindowSizingPolicy.minimumViewport,
                visibleFrame: display.visibleFrame
            ),
            to: window,
            force: mediaRequest.force,
            preserveCurrentFrame: shouldPreserveFileFrame(in: mediaRequest.browsingSessionID),
            intent: mediaRequest.intent
        )
    }

    func fitTextDocument(
        window: NSWindow,
        assetID: URL,
        presentationSessionID: UUID? = nil,
        browsingSessionID: UUID? = nil,
        display: ViewerDisplayContext? = nil,
        force: Bool = false
    ) {
        guard let display = display ?? ViewerDisplayContext(window: window) else { return }
        let availableContentSize = window.contentRect(forFrameRect: display.visibleFrame).size
        let request = ViewerFitRequest(
            subject: presentationSessionID.map(ViewerFitSubject.textDocumentSession)
                ?? .textDocumentURL(assetID),
            availableContentSize: availableContentSize,
            backingScale: display.backingScale
        )
        let contentSize = policy.fittedTextDocumentContentSize(
            availableContentSize: availableContentSize
        )
        applyFit(
            request,
            geometry: ViewerFitGeometry(
                contentSize: contentSize,
                minimumContentSize: CGSize(width: 520, height: 360),
                visibleFrame: display.visibleFrame
            ),
            to: window,
            force: force,
            preserveCurrentFrame: shouldPreserveFileFrame(in: browsingSessionID)
        )
    }

    func fitFailure(
        window: NSWindow,
        assetID: URL,
        presentationSessionID: UUID? = nil,
        browsingSessionID: UUID? = nil,
        display: ViewerDisplayContext? = nil,
        force: Bool = false
    ) {
        let display = placeholderDisplay(for: window, explicit: display)
        if let browsingSessionID {
            activeBrowsingSessionID = browsingSessionID
        }
        let availableContentSize = window.contentRect(forFrameRect: display.visibleFrame).size
        let contentSize = CGSize(
            width: min(Self.emptyContentSize.width, availableContentSize.width),
            height: min(Self.emptyContentSize.height, availableContentSize.height)
        )
        applyFit(
            ViewerFitRequest(
                subject: presentationSessionID.map(ViewerFitSubject.failureSession)
                    ?? .failureURL(assetID),
                availableContentSize: availableContentSize,
                backingScale: display.backingScale
            ),
            geometry: ViewerFitGeometry(
                contentSize: contentSize,
                minimumContentSize: contentSize,
                visibleFrame: display.visibleFrame
            ),
            to: window,
            force: force,
            preserveCurrentFrame: fittedRequest?.subject.representsFile == true
        )
    }

    private func shouldPreserveFileFrame(in browsingSessionID: UUID?) -> Bool {
        defer {
            if let browsingSessionID {
                activeBrowsingSessionID = browsingSessionID
            }
        }
        guard let browsingSessionID,
              activeBrowsingSessionID == browsingSessionID,
              preferences.windowBrowsingBehavior == .keepSize
        else { return false }
        return fittedRequest?.subject.representsFile == true
    }

    private func placeholderDisplay(
        for window: NSWindow,
        explicit display: ViewerDisplayContext?
    ) -> ViewerDisplayContext {
        if let display { return display }
        if let display = ViewerDisplayContext(window: window) { return display }
        return ViewerDisplayContext(
            visibleFrame: CGRect(origin: window.frame.origin, size: Self.emptyContentSize),
            backingScale: max(window.backingScaleFactor, 1)
        )
    }

    @discardableResult
    private func applyFit(
        _ request: ViewerFitRequest,
        geometry: ViewerFitGeometry,
        to window: NSWindow,
        force: Bool,
        preserveCurrentFrame: Bool = false,
        intent: ViewerFitIntent = .immediate
    ) -> CGSize {
        guard !window.styleMask.contains(.fullScreen) else {
            return window.contentRect(forFrameRect: window.frame).size
        }
        fittedDisplayContext = ViewerDisplayContext(
            visibleFrame: geometry.visibleFrame,
            backingScale: request.backingScale
        )
        if request == fittedRequest, !force {
            return window.contentRect(forFrameRect: window.frame).size
        }
        let previousRequest = fittedRequest
        let preservesExistingFileFrame = preserveCurrentFrame
            && fittedRequest?.subject.representsFile == true
        fittedRequest = request
        var minimumContentSize = CGSize(
            width: min(geometry.minimumContentSize.width, geometry.contentSize.width),
            height: min(geometry.minimumContentSize.height, geometry.contentSize.height)
        )
        if preservesExistingFileFrame {
            let currentContentSize = window.contentRect(forFrameRect: window.frame).size
            minimumContentSize = CGSize(
                width: min(minimumContentSize.width, currentContentSize.width),
                height: min(minimumContentSize.height, currentContentSize.height)
            )
        }
        self.minimumContentSize = minimumContentSize
        window.contentMinSize = minimumContentSize

        if preservesExistingFileFrame {
            let preservedSize = CGSize(
                width: min(window.frame.width, geometry.visibleFrame.width),
                height: min(window.frame.height, geometry.visibleFrame.height)
            )
            let preservedFrame = policy.constrainedFrame(
                size: preservedSize,
                around: CGPoint(x: window.frame.midX, y: window.frame.midY),
                visibleFrame: geometry.visibleFrame
            )
            return applyWindowFrame(
                preservedFrame,
                to: window,
                previousRequest: previousRequest,
                intent: intent
            )
        }

        let fittedFrameSize = window.frameRect(
            forContentRect: CGRect(origin: .zero, size: geometry.contentSize)
        ).size
        let fittedFrame = policy.constrainedFrame(
            size: fittedFrameSize,
            around: CGPoint(x: window.frame.midX, y: window.frame.midY),
            visibleFrame: geometry.visibleFrame
        )
        return applyWindowFrame(
            fittedFrame,
            to: window,
            previousRequest: previousRequest,
            intent: intent
        )
    }

    private func applyWindowFrame(
        _ proposedFrame: CGRect,
        to window: NSWindow,
        previousRequest: ViewerFitRequest?,
        intent: ViewerFitIntent
    ) -> CGSize {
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
            let interval = signposter.beginInterval("WindowMorph", id: signposter.makeSignpostID())
            NSAnimationContext.animate(.smooth(duration: duration)) {
                window.animator().setFrame(targetFrame, display: true)
            } completion: {
                signposter.endInterval("WindowMorph", interval)
            }
            achievedFrame = targetFrame
        } else {
            window.setFrame(targetFrame, display: true)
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
        display: ViewerDisplayContext? = nil
    ) -> TextDocumentWindowScalePlan? {
        guard preferences.zoomBehavior == .windowThenCanvas,
              fittedRequest?.subject.isTextDocument == true,
              !window.styleMask.contains(.fullScreen),
              requestedMagnification.isFinite, requestedMagnification > 0,
              let display = display ?? fittedDisplayContext ?? ViewerDisplayContext(window: window)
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

        return TextDocumentWindowScalePlan(
            sourceFrame: currentFrame,
            targetFrame: targetFrame,
            contentSize: window.contentRect(forFrameRect: targetFrame).size,
            documentMagnification: documentMagnification,
            windowMagnification: windowMagnification,
            anchor: anchor
        )
    }

    func commitTextDocumentScale(
        window: NSWindow,
        plan: TextDocumentWindowScalePlan,
        display: ViewerDisplayContext? = nil
    ) -> TextDocumentWindowScale? {
        guard preferences.zoomBehavior == .windowThenCanvas,
              fittedRequest?.subject.isTextDocument == true,
              !window.styleMask.contains(.fullScreen),
              let display = display ?? fittedDisplayContext ?? ViewerDisplayContext(window: window)
        else { return nil }

        let pixelTolerance = 0.5 / max(display.backingScale, 1)
        guard framesMatch(window.frame, plan.sourceFrame, tolerance: pixelTolerance) else {
            return nil
        }
        if plan.targetFrame != plan.sourceFrame {
            window.setFrame(plan.targetFrame, display: false)
        }
        let actualFrame = window.frame
        zoomState = ViewerWindowZoomState(
            magnification: plan.windowMagnification,
            frame: actualFrame,
            anchor: plan.anchor
        )
        return TextDocumentWindowScale(
            contentSize: window.contentRect(forFrameRect: actualFrame).size,
            documentMagnification: plan.documentMagnification,
            windowMagnification: plan.windowMagnification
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

    private func framesMatch(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat) -> Bool {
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
