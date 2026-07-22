import SwiftUI

struct HorizontalMediaNavigationSurface<Content: View>: NSViewRepresentable {
    let navigate: (NavigationDirection) -> Void
    @ViewBuilder let content: Content

    func makeNSView(context _: Context) -> HorizontalMediaNavigationHostingView<Content> {
        let view = HorizontalMediaNavigationHostingView(rootView: content)
        view.navigate = navigate
        return view
    }

    func updateNSView(_ view: HorizontalMediaNavigationHostingView<Content>, context _: Context) {
        view.rootView = content
        view.navigate = navigate
    }
}

@MainActor
protocol HorizontalMediaNavigationSurfaceHosting: NSView {}

final class HorizontalMediaNavigationHostingView<Content: View>: NSHostingView<Content> {
    var navigate: (NavigationDirection) -> Void = { _ in }
    private var gesture = MediaNavigationGesture()

    override func scrollWheel(with event: NSEvent) {
        if case let .horizontal(direction) = gesture.consume(event) {
            navigate(direction)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

extension HorizontalMediaNavigationHostingView: HorizontalMediaNavigationSurfaceHosting {}
