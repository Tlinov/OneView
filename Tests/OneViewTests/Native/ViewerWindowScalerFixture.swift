import AppKit
@testable import OneView
@testable import OneViewApplication

@MainActor
func viewerWindowScalerFixture(
    plan: @escaping (CGFloat) -> CGSize?,
    commit: @escaping (CGSize) -> CGSize = { $0 }
) -> ViewerWindowScaler {
    ViewerWindowScaler(
        plan: { factor, _ in
            guard let contentSize = plan(factor) else { return nil }
            return ViewerWindowZoomPlan(
                sourceFrame: .zero,
                targetFrame: CGRect(origin: .zero, size: contentSize),
                contentSize: contentSize,
                sourceMagnification: 1,
                magnification: factor,
                anchor: .zero,
                backingScale: 1
            )
        },
        commit: { plan in
            ViewerWindowZoomTransition(contentSize: commit(plan.contentSize))
        }
    )
}

@MainActor
func scaleViewerWindow(
    _ controller: ViewerPresentationGeometryController,
    window: NSWindow,
    factor: CGFloat,
    display: ViewerDisplayContext? = nil
) -> ViewerWindowZoomTransition? {
    let scaler = controller.windowScaler(for: window, display: display)
    guard let plan = scaler.plan(factor, nil) else { return nil }
    return scaler.commit(plan)
}
