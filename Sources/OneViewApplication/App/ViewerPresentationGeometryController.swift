import AppKit
import OneView

@MainActor
final class ViewerPresentationGeometryController {
    static let emptyContentSize = CGSize(width: 360, height: 360)

    let policy: ViewerWindowSizingPolicy
    let morphTimingPolicy: ViewerWindowMorphTimingPolicy
    let preferences: OneViewPreferences
    let shouldReduceMotion: () -> Bool
    private(set) weak var window: NSWindow?
    var fittedRequest: ViewerFitRequest?
    var activeBrowsingSessionID: UUID?
    var fittedFrameSize: CGSize = .zero
    var minimumContentSize: CGSize = .zero
    var fittedDisplayContext: ViewerDisplayContext?
    var zoomState: ViewerWindowZoomState?
    var interfaceHeight: CGFloat = 0
    var windowMorphOperation: WindowMorphOperation?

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
        stopWindowMorph()
        self.window = window
    }

    isolated deinit {
        stopWindowMorph()
    }

    func fitPresentedImage(
        _ presentationID: MediaPresentationID,
        sourceGeometry: ImageSourceGeometry,
        browsingSessionID: UUID,
        animatesWindowTransition: Bool = true
    ) -> CGSize? {
        guard let window else { return nil }
        return fit(
            window: window,
            request: ViewerMediaFitRequest(
                assetID: presentationID.assetID,
                presentationSessionID: presentationID.presentationSessionID,
                browsingSessionID: browsingSessionID,
                sourceGeometry: sourceGeometry,
                display: fittedDisplayContext,
                force: false,
                intent: animatesWindowTransition ? .visibleImageChange : .immediate
            )
        ).map { mediaViewport(in: $0) }
    }
}
