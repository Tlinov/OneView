import Foundation

/// Measures the first AppKit construction and update performed by one SwiftUI
/// presentation identity. Later view refreshes belong to UpdatePresentation,
/// not to the mount receipt that completes a file transition.
enum PresentationMountMeasurement {
    static func make<Value>(_ operation: () -> Value) -> Value {
        PresentationInstrumentation.measure(
            "MakePresentationSurface",
            operation: operation
        )
    }
}

final class PresentationMountReceipt {
    private var measured = false

    func update(
        onFirstMount: () -> Void = {},
        operation: () -> Void
    ) {
        guard !measured else {
            operation()
            return
        }
        measured = true
        PresentationInstrumentation.measure(
            "MountPresentation",
            operation: operation
        )
        onFirstMount()
    }
}
