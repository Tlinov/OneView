import AppKit
import OneView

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
