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

struct TextDocumentWindowScale: Equatable {
    let contentSize: CGSize
    let documentMagnification: CGFloat
    let windowMagnification: CGFloat
}

struct TextDocumentWindowScalePlan: Equatable {
    let sourceFrame: CGRect
    let targetFrame: CGRect
    let contentSize: CGSize
    let documentMagnification: CGFloat
    let windowMagnification: CGFloat
    let anchor: CGPoint
}

@MainActor
struct TextDocumentWindowScaler {
    let plan: (_ magnification: CGFloat) -> TextDocumentWindowScalePlan?
    let commit: (_ plan: TextDocumentWindowScalePlan) -> TextDocumentWindowScale?

    static let inert = Self(plan: { _ in nil }, commit: { _ in nil })
}

@MainActor
final class ViewerPresentationGeometryController {
    static let emptyContentSize = CGSize(width: 360, height: 360)

    private enum FitSubject: Equatable {
        case empty
        case failureURL(URL)
        case failureSession(UUID)
        case mediaURL(URL)
        case mediaSession(UUID)
        case textDocumentURL(URL)
        case textDocumentSession(UUID)

        var isTextDocument: Bool {
            switch self {
            case .textDocumentURL, .textDocumentSession:
                true
            case .empty, .failureURL, .failureSession, .mediaURL, .mediaSession:
                false
            }
        }

        var representsFile: Bool {
            if case .empty = self { return false }
            return true
        }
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

    private struct FitGeometry {
        let contentSize: CGSize
        let minimumContentSize: CGSize
        let visibleFrame: CGRect
    }

    private let policy: ViewerWindowSizingPolicy
    private let preferences: ImagenPreferences
    private weak var window: NSWindow?
    private var fittedRequest: FitRequest?
    private var activeBrowsingSessionID: UUID?
    private var fittedFrameSize: CGSize = .zero
    private var minimumContentSize: CGSize = .zero
    private var zoomState: WindowZoomState?

    init(
        preferences: ImagenPreferences = ImagenPreferences(),
        policy: ViewerWindowSizingPolicy = ViewerWindowSizingPolicy()
    ) {
        self.preferences = preferences
        self.policy = policy
    }

    func attach(to window: NSWindow) {
        self.window = window
    }

    func zoom(by factor: CGFloat) -> ViewerWindowZoomTransition? {
        guard let window else { return nil }
        return zoom(window: window, factor: factor)
    }

    var textWindowScaler: TextDocumentWindowScaler {
        TextDocumentWindowScaler(
            plan: { [weak self] magnification in
                guard let self, let window else { return nil }
                return planTextDocumentScale(
                    window: window,
                    magnification: magnification
                )
            },
            commit: { [weak self] plan in
                guard let self, let window else { return nil }
                return commitTextDocumentScale(window: window, plan: plan)
            }
        )
    }

    func fitPresentedImage(
        _ presentationID: MediaPresentationID,
        sourceGeometry: ImageSourceGeometry,
        browsingSessionID: UUID
    ) -> CGSize? {
        guard let window else { return nil }
        return fit(
            window: window,
            assetID: presentationID.assetID,
            presentationSessionID: presentationID.presentationSessionID,
            browsingSessionID: browsingSessionID,
            sourceGeometry: sourceGeometry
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
            FitRequest(
                subject: .empty,
                availableContentSize: availableContentSize,
                backingScale: display.backingScale
            ),
            geometry: FitGeometry(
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
        guard let display = display ?? ViewerDisplayContext(window: window) else { return nil }
        let imagePointSize = sourceGeometry.naturalPointSize(backingScale: display.backingScale)
        let request = FitRequest(
            subject: presentationSessionID.map(FitSubject.mediaSession) ?? .mediaURL(assetID),
            availableContentSize: window.contentRect(forFrameRect: display.visibleFrame).size,
            backingScale: display.backingScale
        )
        let contentSize = policy.fittedContentSize(
            imagePointSize: imagePointSize,
            availableContentSize: request.availableContentSize
        )
        return applyFit(
            request,
            geometry: FitGeometry(
                contentSize: contentSize,
                minimumContentSize: ViewerWindowSizingPolicy.minimumViewport,
                visibleFrame: display.visibleFrame
            ),
            to: window,
            force: force,
            preserveCurrentFrame: shouldPreserveFileFrame(in: browsingSessionID)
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
        let request = FitRequest(
            subject: presentationSessionID.map(FitSubject.textDocumentSession)
                ?? .textDocumentURL(assetID),
            availableContentSize: availableContentSize,
            backingScale: display.backingScale
        )
        let contentSize = policy.fittedTextDocumentContentSize(
            availableContentSize: availableContentSize
        )
        applyFit(
            request,
            geometry: FitGeometry(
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
            FitRequest(
                subject: presentationSessionID.map(FitSubject.failureSession)
                    ?? .failureURL(assetID),
                availableContentSize: availableContentSize,
                backingScale: display.backingScale
            ),
            geometry: FitGeometry(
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
        _ request: FitRequest,
        geometry: FitGeometry,
        to window: NSWindow,
        force: Bool,
        preserveCurrentFrame: Bool = false
    ) -> CGSize {
        guard !window.styleMask.contains(.fullScreen) else {
            return window.contentRect(forFrameRect: window.frame).size
        }
        if request == fittedRequest, !force {
            return window.contentRect(forFrameRect: window.frame).size
        }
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
            if window.frame != preservedFrame {
                window.setFrame(preservedFrame, display: true)
            }
            fittedFrameSize = window.frame.size
            zoomState = WindowZoomState(
                magnification: 1,
                frame: window.frame,
                anchor: CGPoint(x: window.frame.midX, y: window.frame.midY)
            )
            return window.contentRect(forFrameRect: window.frame).size
        }

        let fittedFrameSize = window.frameRect(
            forContentRect: CGRect(origin: .zero, size: geometry.contentSize)
        ).size
        self.fittedFrameSize = fittedFrameSize
        let fittedFrame = policy.constrainedFrame(
            size: fittedFrameSize,
            around: CGPoint(x: window.frame.midX, y: window.frame.midY),
            visibleFrame: geometry.visibleFrame
        )
        window.setFrame(fittedFrame, display: true)
        zoomState = WindowZoomState(
            magnification: 1,
            frame: window.frame,
            anchor: CGPoint(x: window.frame.midX, y: window.frame.midY)
        )
        return window.contentRect(forFrameRect: window.frame).size
    }
}

extension ViewerPresentationGeometryController {
    func zoom(
        window: NSWindow,
        factor: CGFloat,
        display: ViewerDisplayContext? = nil
    ) -> ViewerWindowZoomTransition? {
        guard preferences.zoomBehavior == .windowThenCanvas,
              fittedRequest != nil,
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

    func planTextDocumentScale(
        window: NSWindow,
        magnification requestedMagnification: CGFloat,
        display: ViewerDisplayContext? = nil
    ) -> TextDocumentWindowScalePlan? {
        guard preferences.zoomBehavior == .windowThenCanvas,
              fittedRequest?.subject.isTextDocument == true,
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
              let display = display ?? ViewerDisplayContext(window: window)
        else { return nil }

        let pixelTolerance = 0.5 / max(display.backingScale, 1)
        guard framesMatch(window.frame, plan.sourceFrame, tolerance: pixelTolerance) else {
            return nil
        }
        if plan.targetFrame != plan.sourceFrame {
            window.setFrame(plan.targetFrame, display: false)
        }
        let actualFrame = window.frame
        zoomState = WindowZoomState(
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
    ) -> WindowZoomBounds {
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

    func noteManualResize(of window: NSWindow) {
        guard fittedRequest != nil, !window.styleMask.contains(.fullScreen) else { return }
        fittedFrameSize = window.frame.size
        zoomState = WindowZoomState(
            magnification: 1,
            frame: window.frame,
            anchor: CGPoint(x: window.frame.midX, y: window.frame.midY)
        )
    }
}
