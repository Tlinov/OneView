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
    package let magnification: CGFloat
    package let anchor: CGPoint
    package let backingScale: CGFloat

    package init(
        sourceFrame: CGRect,
        targetFrame: CGRect,
        contentSize: CGSize,
        magnification: CGFloat,
        anchor: CGPoint,
        backingScale: CGFloat
    ) {
        self.sourceFrame = sourceFrame
        self.targetFrame = targetFrame
        self.contentSize = contentSize
        self.magnification = magnification
        self.anchor = anchor
        self.backingScale = backingScale
    }
}

@MainActor
package struct ViewerWindowScaler {
    package let plan: (_ factor: CGFloat) -> ViewerWindowZoomPlan?
    package let commit: (_ plan: ViewerWindowZoomPlan) -> ViewerWindowZoomTransition?

    package static let inert = Self(plan: { _ in nil }, commit: { _ in nil })

    package init(
        plan: @escaping (_ factor: CGFloat) -> ViewerWindowZoomPlan?,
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
