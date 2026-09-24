import AppKit
import OneView

extension ViewerPresentationGeometryController {
    /// Resolves the exact content viewport a pending media surface will receive
    /// without mutating either the fitted session or NSWindow. Preparation can
    /// therefore render the first remote frame in its final shape.
    func preparationContentSize(
        window: NSWindow,
        sourceGeometry: ImageSourceGeometry,
        browsingSessionID: UUID,
        reservedHeight: CGFloat? = nil,
        display requestedDisplay: ViewerDisplayContext? = nil
    ) -> CGSize? {
        guard let display = requestedDisplay ?? ViewerDisplayContext(window: window) else {
            return nil
        }
        let preservesCurrentFrame = activeBrowsingSessionID == browsingSessionID
            && preferences.windowBrowsingBehavior == .keepSize
            && fittedRequest?.subject.representsFile == true
        if preservesCurrentFrame {
            return mediaViewport(
                in: window.contentRect(forFrameRect: window.frame).size,
                reservedHeight: reservedHeight
            )
        }

        let availableContentSize = window.contentRect(forFrameRect: display.visibleFrame).size
        let imagePointSize = sourceGeometry.naturalPointSize(
            backingScale: display.backingScale
        )
        let fittedContentSize = windowContent(containing: policy.fittedContentSize(
            imagePointSize: imagePointSize,
            availableContentSize: mediaViewport(in: availableContentSize, reservedHeight: reservedHeight)
        ), reservedHeight: reservedHeight)
        let fittedFrameSize = window.frameRect(
            forContentRect: CGRect(origin: .zero, size: fittedContentSize)
        ).size
        let fittedFrame = policy.pixelAlignedFrame(
            policy.constrainedFrame(
                size: fittedFrameSize,
                around: CGPoint(x: window.frame.midX, y: window.frame.midY),
                visibleFrame: display.visibleFrame
            ),
            backingScale: display.backingScale
        )
        return mediaViewport(in: window.contentRect(forFrameRect: fittedFrame).size, reservedHeight: reservedHeight)
    }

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
    func fit(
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
        let contentSize = windowContent(containing: policy.fittedContentSize(
            imagePointSize: imagePointSize,
            availableContentSize: mediaViewport(in: request.availableContentSize)
        ))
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
        let contentSize = windowContent(containing: policy.fittedTextDocumentContentSize(
            availableContentSize: mediaViewport(in: availableContentSize)
        ))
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
