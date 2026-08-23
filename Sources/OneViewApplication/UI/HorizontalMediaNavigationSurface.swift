import OneView
import SwiftUI

struct HorizontalMediaNavigationSurface<Content: View>: NSViewRepresentable {
    let navigate: (NavigationDirection) -> Void
    let isEnabled: Bool
    var canNavigate: (NavigationDirection) -> Bool = { _ in true }
    @ViewBuilder let content: Content

    func makeNSView(context _: Context) -> HorizontalMediaNavigationHostingView<Content> {
        let view = HorizontalMediaNavigationHostingView(rootView: content)
        view.navigate = navigate
        view.isNavigationEnabled = isEnabled
        view.canNavigate = canNavigate
        return view
    }

    func updateNSView(_ view: HorizontalMediaNavigationHostingView<Content>, context _: Context) {
        view.rootView = content
        view.navigate = navigate
        view.isNavigationEnabled = isEnabled
        view.canNavigate = canNavigate
    }
}

@MainActor
protocol HorizontalMediaNavigationSurfaceHosting: NSView {}

final class HorizontalMediaNavigationHostingView<Content: View>: NSHostingView<Content> {
    var navigate: (NavigationDirection) -> Void = { _ in }
    var isNavigationEnabled = true
    var canNavigate: (NavigationDirection) -> Bool = { _ in true }
    private var gestureRouter = MediaScrollGestureRouter()

    override func scrollWheel(with event: NSEvent) {
        switch gestureRouter.route(
            event,
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { [weak self] swipe in
                guard let self, isNavigationEnabled else { return false }
                guard case let .horizontal(direction) = swipe else { return false }
                return canNavigate(direction)
            }
        ) {
        case let .navigate(.horizontal(direction)):
            navigate(direction)
        case .viewport:
            super.scrollWheel(with: event)
        case .navigate(.vertical), .suppress:
            break
        }
    }
}

extension HorizontalMediaNavigationHostingView: HorizontalMediaNavigationSurfaceHosting {}
