import Foundation

/// Measures the AppKit construction and first update performed by one SwiftUI
/// presentation identity. An identity may be rebuilt while SwiftUI reconciles
/// the hierarchy, so these intervals measure surface work rather than accepted
/// file transitions.
package enum PresentationMountMeasurement {
    package static func make<Value>(_ operation: () -> Value) -> Value {
        PresentationInstrumentation.measure(
            "MakePresentationSurface",
            operation: operation
        )
    }
}

package final class PresentationMountReceipt {
    private var measured = false

    package init() {}

    package func update(
        onFirstMount: () -> Void = {},
        operation: () -> Void
    ) {
        guard !measured else {
            operation()
            return
        }
        measured = true
        PresentationInstrumentation.measure(
            "UpdatePresentationSurface",
            operation: operation
        )
        onFirstMount()
    }
}
