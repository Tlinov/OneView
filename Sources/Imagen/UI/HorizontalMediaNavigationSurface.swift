import SwiftUI

struct HorizontalMediaNavigationSurface<Content: View>: NSViewRepresentable {
    let navigate: (NavigationDirection) -> Void
    @ViewBuilder let content: Content

    func makeNSView(context _: Context) -> HorizontalMediaNavigationHostingView {
        let view = HorizontalMediaNavigationHostingView(rootView: AnyView(content))
        view.navigate = navigate
        return view
    }

    func updateNSView(_ view: HorizontalMediaNavigationHostingView, context _: Context) {
        view.rootView = AnyView(content)
        view.navigate = navigate
    }
}

final class HorizontalMediaNavigationHostingView: NSHostingView<AnyView> {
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
