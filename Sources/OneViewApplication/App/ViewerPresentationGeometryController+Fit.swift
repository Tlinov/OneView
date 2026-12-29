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
        display requestedDisplay: ViewerDisplayContext? = nil
    ) -> CGSize? {
        if window.styleMask.contains(.fullScreen) {
            return window.contentRect(forFrameRect: window.frame).size
        }
        guard let display = requestedDisplay ?? ViewerDisplayContext(window: window) else {
            return nil
        }
        let preservesCurrentFrame = activeBrowsingSessionID == browsingSessionID
            && preferences.windowBrowsingBehavior == .keepSize
            && fittedRequest?.subject.representsFile == true
        if preservesCurrentFrame {
            return window.contentRect(forFrameRect: window.frame).size
        }

        let availableContentSize = window.contentRect(forFrameRect: display.visibleFrame).size
        let imagePointSize = sourceGeometry.naturalPointSize(
            backingScale: display.backingScale
        )
        let fittedContentSize = policy.fittedContentSize(
            imagePointSize: imagePointSize,
            availableContentSize: availableContentSize
        )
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
        return window.contentRect(forFrameRect: fittedFrame).size
    }

    func preparationTextContentSize(
        window: NSWindow,
        viewMode: TextDocumentViewMode,
        browsingSessionID: UUID,
        display requestedDisplay: ViewerDisplayContext? = nil
    ) -> CGSize? {
        if window.styleMask.contains(.fullScreen) {
            return window.contentRect(forFrameRect: window.frame).size
        }
        guard let display = requestedDisplay ?? ViewerDisplayContext(window: window) else {
            return nil
        }
        let preservesCurrentFrame = activeBrowsingSessionID == browsingSessionID
            && preferences.windowBrowsingBehavior == .keepSize
            && fittedRequest?.subject.representsFile == true
        if preservesCurrentFrame {
            return window.contentRect(forFrameRect: window.frame).size
        }

        let availableContentSize = window.contentRect(forFrameRect: display.visibleFrame).size
        let contentSize = policy.fittedTextDocumentContentSize(
            availableContentSize: availableContentSize,
            viewMode: viewMode,
            sourceWindowSize: preferences.sourceWindowSize
        )
        let fittedFrameSize = window.frameRect(
            forContentRect: CGRect(origin: .zero, size: contentSize)
        ).size
        let fittedFrame = policy.pixelAlignedFrame(
            policy.constrainedFrame(
                size: fittedFrameSize,
                around: CGPoint(x: window.frame.midX, y: window.frame.midY),
                visibleFrame: display.visibleFrame
            ),
            backingScale: display.backingScale
        )
        return window.contentRect(forFrameRect: fittedFrame).size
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
            backingScale: display.backingScale,
            quarterTurns: mediaRequest.quarterTurns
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
        viewMode: TextDocumentViewMode = .automatic,
        display: ViewerDisplayContext? = nil,
        force: Bool = false
    ) {
        guard let display = display ?? ViewerDisplayContext(window: window) else { return }
        let availableContentSize = window.contentRect(forFrameRect: display.visibleFrame).size
        let request = ViewerFitRequest(
            subject: presentationSessionID.map { .textDocumentSession($0, viewMode) }
                ?? .textDocumentURL(assetID, viewMode),
            availableContentSize: availableContentSize,
            backingScale: display.backingScale
        )
        let contentSize = policy.fittedTextDocumentContentSize(
            availableContentSize: availableContentSize,
            viewMode: viewMode,
            sourceWindowSize: preferences.sourceWindowSize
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
            stopWindowMorph()
            return window.contentRect(forFrameRect: window.frame).size
        }
        fittedDisplayContext = ViewerDisplayContext(
            visibleFrame: geometry.visibleFrame,
            backingScale: request.backingScale
        )
        if request == fittedRequest, !force {
            return window.contentRect(forFrameRect: window.frame).size
        }
        stopWindowMorph()
        let previousRequest = fittedRequest
        let changesTextMode = request.subject.switchesTextMode(from: previousRequest?.subject)
        let preservesExistingFileFrame = preserveCurrentFrame
            && !changesTextMode
            && fittedRequest?.subject.representsFile == true
        fittedRequest = request
        let minimumContentSize = resolvedMinimumContentSize(
            for: geometry,
            in: window,
            preservesExistingFileFrame: preservesExistingFileFrame
        )
        self.minimumContentSize = minimumContentSize
        if window.contentMinSize != minimumContentSize {
            window.contentMinSize = minimumContentSize
        }

        let current = window.frame
        let fittedFrameSize = preservesExistingFileFrame ? current.size
            : window.frameRect(forContentRect: CGRect(origin: .zero, size: geometry.contentSize)).size
        var anchor = CGPoint(x: current.midX, y: current.midY)
        if changesTextMode {
            // Keep the title and mode button under the pointer when changing views.
            anchor = CGPoint(x: current.minX + fittedFrameSize.width / 2, y: current.maxY - fittedFrameSize.height / 2)
        }
        let fittedFrame = policy.constrainedFrame(
            size: fittedFrameSize,
            around: anchor,
            visibleFrame: geometry.visibleFrame
        )
        return applyWindowFrame(
            fittedFrame,
            to: window,
            previousRequest: previousRequest,
            intent: intent
        )
    }

    private func resolvedMinimumContentSize(
        for geometry: ViewerFitGeometry,
        in window: NSWindow,
        preservesExistingFileFrame: Bool
    ) -> CGSize {
        var minimum = CGSize(
            width: min(geometry.minimumContentSize.width, geometry.contentSize.width),
            height: min(geometry.minimumContentSize.height, geometry.contentSize.height)
        )
        if preservesExistingFileFrame {
            let currentContentSize = window.contentRect(forFrameRect: window.frame).size
            minimum = CGSize(
                width: min(minimum.width, currentContentSize.width),
                height: min(minimum.height, currentContentSize.height)
            )
        }
        return minimum
    }
}
