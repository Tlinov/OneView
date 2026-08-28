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
    package let appKitOwnsWindowFrame: Bool

    package init(
        sourceFrame: CGRect,
        targetFrame: CGRect,
        contentSize: CGSize,
        documentMagnification: CGFloat,
        windowMagnification: CGFloat,
        anchor: CGPoint,
        appKitOwnsWindowFrame: Bool
    ) {
        self.sourceFrame = sourceFrame
        self.targetFrame = targetFrame
        self.contentSize = contentSize
        self.documentMagnification = documentMagnification
        self.windowMagnification = windowMagnification
        self.anchor = anchor
        self.appKitOwnsWindowFrame = appKitOwnsWindowFrame
    }
}

package struct TextDocumentViewportInsets: Equatable {
    package let top: CGFloat
    package let left: CGFloat
    package let bottom: CGFloat
    package let right: CGFloat

    package static let zero = Self(top: 0, left: 0, bottom: 0, right: 0)

    package init(top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }

    package init(_ insets: NSEdgeInsets) {
        self.init(
            top: insets.top,
            left: insets.left,
            bottom: insets.bottom,
            right: insets.right
        )
    }
}

package struct TextDocumentWindowScaleRequest {
    package let magnification: CGFloat
    package let viewportAnchor: CGPoint
    package let screenAnchor: CGPoint?
    package let viewportInsets: TextDocumentViewportInsets

    package init(
        magnification: CGFloat,
        viewportAnchor: CGPoint,
        screenAnchor: CGPoint?,
        viewportInsets: TextDocumentViewportInsets
    ) {
        self.magnification = magnification
        self.viewportAnchor = viewportAnchor
        self.screenAnchor = screenAnchor
        self.viewportInsets = viewportInsets
    }
}

@MainActor
package struct TextDocumentWindowScaler {
    package let resolveMagnification: (_ requestedMagnification: CGFloat) -> CGFloat
    package let plan: (_ request: TextDocumentWindowScaleRequest) -> TextDocumentWindowScalePlan?
    package let commit: (_ plan: TextDocumentWindowScalePlan) -> TextDocumentWindowScale?

    package static let inert = Self(
        resolveMagnification: { $0 },
        plan: { _ in nil },
        commit: { _ in nil }
    )

    package init(
        resolveMagnification: @escaping (_ requestedMagnification: CGFloat) -> CGFloat,
        plan: @escaping (
            _ request: TextDocumentWindowScaleRequest
        ) -> TextDocumentWindowScalePlan?,
        commit: @escaping (_ plan: TextDocumentWindowScalePlan) -> TextDocumentWindowScale?
    ) {
        self.resolveMagnification = resolveMagnification
        self.plan = plan
        self.commit = commit
    }
}
