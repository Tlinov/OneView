import OneView
import SwiftUI

struct VideoCanvas: NSViewRepresentable {
    let surface: VideoSurfaceView
    let accessibilityName: String
    let singleClick: () -> Void
    var presentationDidMount: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context _: Context) -> VideoSurfaceView {
        PresentationMountMeasurement.make {
            surface.singleClick = singleClick
            surface.updateAccessibility(name: accessibilityName)
            return surface
        }
    }

    func updateNSView(_ view: VideoSurfaceView, context: Context) {
        context.coordinator.mountReceipt.update(onFirstMount: presentationDidMount) {
            view.singleClick = singleClick
            view.updateAccessibility(name: accessibilityName)
        }
    }

    final class Coordinator {
        let mountReceipt = PresentationMountReceipt()
    }
}
