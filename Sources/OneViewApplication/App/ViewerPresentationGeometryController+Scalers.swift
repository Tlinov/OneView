import AppKit
import OneView

extension ViewerPresentationGeometryController {
    var windowScaler: ViewerWindowScaler {
        guard let window else { return .inert }
        return windowScaler(for: window)
    }

    func windowScaler(
        for window: NSWindow,
        display: ViewerDisplayContext? = nil
    ) -> ViewerWindowScaler {
        ViewerWindowScaler(
            plan: { [weak self, weak window] factor in
                guard let self, let window else { return nil }
                return planWindowZoom(window: window, factor: factor, display: display)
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
            resolveMagnification: { [weak self] requestedMagnification in
                guard let self else { return requestedMagnification }
                return resolveTextDocumentMagnification(
                    window: window,
                    requestedMagnification: requestedMagnification,
                    display: display
                ) ?? requestedMagnification
            },
            plan: { [weak self] request in
                guard let self else { return nil }
                return planTextDocumentScale(
                    window: window,
                    magnification: request.magnification,
                    viewportAnchor: request.viewportAnchor,
                    screenAnchor: request.screenAnchor,
                    viewportInsets: request.viewportInsets,
                    display: display
                )
            },
            commit: { [weak self] plan in
                guard let self else { return nil }
                return commitTextDocumentScale(window: window, plan: plan, display: display)
            }
        )
    }
}
