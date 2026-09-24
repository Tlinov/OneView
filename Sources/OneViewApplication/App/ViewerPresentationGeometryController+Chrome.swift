import AppKit
import OneView

extension ViewerPresentationGeometryController {
    func configureChrome(shown: Bool, presentation: PreparedPresentation?, openingStatus: Bool = false) {
        interfaceHeight = Self.reservedHeight(shown: shown, presentation: presentation, openingStatus: openingStatus)
    }

    static func reservedHeight(
        shown: Bool,
        presentation: PreparedPresentation?,
        openingStatus: Bool = false
    ) -> CGFloat {
        let pdfControls: CGFloat = if case .pdf = presentation, shown { 36 } else { 0 }
        return (shown ? 44 : 0) + pdfControls + (openingStatus ? 30 : 0)
    }

    func mediaViewport(in size: CGSize, reservedHeight: CGFloat? = nil) -> CGSize {
        CGSize(width: size.width, height: max(1, size.height - (reservedHeight ?? interfaceHeight)))
    }

    func windowContent(containing viewport: CGSize, reservedHeight: CGFloat? = nil) -> CGSize {
        CGSize(width: viewport.width, height: viewport.height + (reservedHeight ?? interfaceHeight))
    }

    var pdfWindowScaler: ViewerWindowScaler {
        guard let window else { return .inert }
        // PDF derives its exact viewport from its live native bounds, including
        // the open search bar/sidebar; this plan describes the whole window.
        return windowScaler(for: window)
    }

    func viewportPlan(_ plan: ViewerWindowZoomPlan) -> ViewerWindowZoomPlan {
        ViewerWindowZoomPlan(
            sourceFrame: plan.sourceFrame,
            targetFrame: plan.targetFrame,
            contentSize: mediaViewport(in: plan.contentSize),
            sourceMagnification: plan.sourceMagnification,
            magnification: plan.magnification,
            anchor: plan.anchor,
            backingScale: plan.backingScale
        )
    }
}
