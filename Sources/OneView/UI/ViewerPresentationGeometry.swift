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

package struct TextDocumentWindowScale: Equatable {
    package let contentSize: CGSize
    package let documentMagnification: CGFloat
    package let windowMagnification: CGFloat

    package init(
        contentSize: CGSize,
        documentMagnification: CGFloat,
        windowMagnification: CGFloat
    ) {
        self.contentSize = contentSize
        self.documentMagnification = documentMagnification
        self.windowMagnification = windowMagnification
    }
}

package struct TextDocumentWindowScalePlan: Equatable {
    package let sourceFrame: CGRect
    package let targetFrame: CGRect
    package let contentSize: CGSize
    package let documentMagnification: CGFloat
    package let windowMagnification: CGFloat
    package let anchor: CGPoint

    package init(
        sourceFrame: CGRect,
        targetFrame: CGRect,
        contentSize: CGSize,
        documentMagnification: CGFloat,
        windowMagnification: CGFloat,
        anchor: CGPoint
    ) {
        self.sourceFrame = sourceFrame
        self.targetFrame = targetFrame
        self.contentSize = contentSize
        self.documentMagnification = documentMagnification
        self.windowMagnification = windowMagnification
        self.anchor = anchor
    }
}

@MainActor
package struct TextDocumentWindowScaler {
    package let plan: (_ magnification: CGFloat) -> TextDocumentWindowScalePlan?
    package let commit: (_ plan: TextDocumentWindowScalePlan) -> TextDocumentWindowScale?

    package static let inert = Self(plan: { _ in nil }, commit: { _ in nil })

    package init(
        plan: @escaping (_ magnification: CGFloat) -> TextDocumentWindowScalePlan?,
        commit: @escaping (_ plan: TextDocumentWindowScalePlan) -> TextDocumentWindowScale?
    ) {
        self.plan = plan
        self.commit = commit
    }
}
