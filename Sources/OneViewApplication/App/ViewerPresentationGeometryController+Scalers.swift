import AppKit
import OneView

extension ViewerPresentationGeometryController {
    var windowScaler: ViewerWindowScaler {
        guard let window else { return .inert }
        let native = windowScaler(for: window)
        return ViewerWindowScaler(plan: { [weak self] factor, anchor in
            guard let self, let plan = native.plan(factor, anchor) else { return nil }
            return viewportPlan(plan)
        }, commit: { [weak self] plan in
            guard let self, let result = native.commit(plan) else { return nil }
            return ViewerWindowZoomTransition(contentSize: mediaViewport(in: result.contentSize))
        })
    }

    func windowScaler(
        for window: NSWindow,
        display: ViewerDisplayContext? = nil
    ) -> ViewerWindowScaler {
        ViewerWindowScaler(
            plan: { [weak self, weak window] factor, screenAnchor in
                guard let self, let window else { return nil }
                return planWindowZoom(
                    window: window,
                    factor: factor,
                    screenAnchor: screenAnchor,
                    display: display
                )
            },
            commit: { [weak self, weak window] plan in
                guard let self, let window else { return nil }
                return commitWindowZoom(window: window, plan: plan)
            }
        )
    }

    var textWindowScaler: TextDocumentWindowScaler {
        guard let window else { return .inert }
        return textWindowScaler(for: window)
    }

    func textWindowScaler(
        for window: NSWindow,
        display: ViewerDisplayContext? = nil
    ) -> TextDocumentWindowScaler {
        TextDocumentWindowScaler(
            resolveMagnification: { [weak self, weak window] requestedMagnification in
                guard let self, let window else { return nil }
                return resolveWindowMagnification(
                    window: window,
                    requestedMagnification: requestedMagnification,
                    display: display
                )
            },
            plan: { [weak self, weak window] magnification in
                guard let self, let window else { return nil }
                return planWindowScale(
                    window: window,
                    magnification: magnification,
                    display: display
                )
            },
            commit: { [weak self, weak window] plan in
                guard let self, let window else { return nil }
                return commitWindowZoom(window: window, plan: plan)
            }
        )
    }
}
