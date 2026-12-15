import AppKit

package struct ViewerWindowZoomTransition: Equatable {
    package let contentSize: CGSize

    package init(contentSize: CGSize) {
        self.contentSize = contentSize
    }
}

package struct ViewerWindowZoomPlan: Equatable {
    package let sourceFrame: CGRect
    package let targetFrame: CGRect
    package let contentSize: CGSize
    package let sourceMagnification: CGFloat
    package let magnification: CGFloat
    package let anchor: CGPoint
    package let backingScale: CGFloat

    package init(
        sourceFrame: CGRect,
        targetFrame: CGRect,
        contentSize: CGSize,
        sourceMagnification: CGFloat,
        magnification: CGFloat,
        anchor: CGPoint,
        backingScale: CGFloat
    ) {
        self.sourceFrame = sourceFrame
        self.targetFrame = targetFrame
        self.contentSize = contentSize
        self.sourceMagnification = sourceMagnification
        self.magnification = magnification
        self.anchor = anchor
        self.backingScale = backingScale
    }
}

@MainActor
package struct ViewerWindowScaler {
    /// Builds one native-window step around the gesture's point in screen
    /// coordinates. Commands pass `nil` and retain the current window anchor.
    package let plan: (
        _ factor: CGFloat,
        _ screenAnchor: CGPoint?
    ) -> ViewerWindowZoomPlan?
    package let commit: (_ plan: ViewerWindowZoomPlan) -> ViewerWindowZoomTransition?

    package static let inert = Self(plan: { _, _ in nil }, commit: { _ in nil })

    package init(
        plan: @escaping (
            _ factor: CGFloat,
            _ screenAnchor: CGPoint?
        ) -> ViewerWindowZoomPlan?,
        commit: @escaping (_ plan: ViewerWindowZoomPlan) -> ViewerWindowZoomTransition?
    ) {
        self.plan = plan
        self.commit = commit
    }
}

@MainActor
package struct TextDocumentWindowScaler {
    package let resolveMagnification: (_ requestedMagnification: CGFloat) -> CGFloat?
    package let plan: (_ magnification: CGFloat) -> ViewerWindowZoomPlan?
    package let commit: (_ plan: ViewerWindowZoomPlan) -> ViewerWindowZoomTransition?

    package static let inert = Self(
        resolveMagnification: { $0 },
        plan: { _ in nil },
        commit: { _ in nil }
    )

    package init(
        resolveMagnification: @escaping (_ requestedMagnification: CGFloat) -> CGFloat?,
        plan: @escaping (_ magnification: CGFloat) -> ViewerWindowZoomPlan?,
        commit: @escaping (_ plan: ViewerWindowZoomPlan) -> ViewerWindowZoomTransition?
    ) {
        self.resolveMagnification = resolveMagnification
        self.plan = plan
        self.commit = commit
    }
}
