import SwiftUI

/// SwiftUI mounts the native text surface already owned by its presentation.
/// Document preparation and atomic replacement belong to
/// `TextPresentationController`, not to this view adapter.
struct TextPresentationView: NSViewRepresentable {
    let presentation: TextPresentationController
    let sourceRevision: Int
    let allowsEditing: Bool
    let behavior: TextDocumentSurfaceBehavior
    var presentationDidMount: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(presentation: presentation)
    }

    func makeNSView(context: Context) -> NSView {
        PresentationMountMeasurement.make {
            context.coordinator.presentation.attachToViewHierarchy(
                lease: context.coordinator.viewHierarchyLease
            )
            return context.coordinator.presentation.canvasView
        }
    }

    func updateNSView(_: NSView, context: Context) {
        context.coordinator.mountReceipt.update(onFirstMount: presentationDidMount) {
            context.coordinator.presentation.update(
                allowsEditing: allowsEditing,
                behavior: behavior
            )
        }
    }

    static func dismantleNSView(_: NSView, coordinator: Coordinator) {
        coordinator.presentation.detachFromViewHierarchy(
            lease: coordinator.viewHierarchyLease
        )
    }

    final class Coordinator {
        let presentation: TextPresentationController
        let viewHierarchyLease = UUID()
        let mountReceipt = PresentationMountReceipt()

        init(presentation: TextPresentationController) {
            self.presentation = presentation
        }
    }
}
