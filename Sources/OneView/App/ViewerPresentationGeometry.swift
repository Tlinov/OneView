import AppKit

enum ViewerFitIntent {
    case immediate
    case visibleImageChange
}

struct ViewerMediaFitRequest {
    let assetID: URL
    let presentationSessionID: UUID?
    let browsingSessionID: UUID?
    let sourceGeometry: ImageSourceGeometry
    let display: ViewerDisplayContext?
    let force: Bool
    let intent: ViewerFitIntent
}

enum ViewerFitSubject: Equatable {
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

struct ViewerFitRequest: Equatable {
    let subject: ViewerFitSubject
    let availableContentSize: CGSize
    let backingScale: CGFloat
}

struct ViewerWindowZoomState {
    let magnification: CGFloat
    let frame: CGRect
    let anchor: CGPoint
}

struct ViewerWindowZoomBounds {
    let minimumFrameSize: CGSize
    let minimumMagnification: CGFloat
    let maximumMagnification: CGFloat
}

struct ViewerFitGeometry {
    let contentSize: CGSize
    let minimumContentSize: CGSize
    let visibleFrame: CGRect
}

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

struct ViewerWindowZoomPlan: Equatable {
    let sourceFrame: CGRect
    let targetFrame: CGRect
    let contentSize: CGSize
    let magnification: CGFloat
    let anchor: CGPoint
    let backingScale: CGFloat
}

@MainActor
struct ViewerWindowScaler {
    let plan: (_ factor: CGFloat) -> ViewerWindowZoomPlan?
    let commit: (_ plan: ViewerWindowZoomPlan) -> ViewerWindowZoomTransition?

    static let inert = Self(plan: { _ in nil }, commit: { _ in nil })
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
