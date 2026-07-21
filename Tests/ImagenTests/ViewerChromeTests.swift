import AppKit
@testable import Imagen
import SwiftUI
import Testing

struct ViewerChromeTests {
    @MainActor
    @Test func positionLabelFollowsTheVisibleAssetRatherThanPendingSelection() {
        let first = ImageAsset(url: URL(fileURLWithPath: "/tmp/01.png"))
        let second = ImageAsset(url: URL(fileURLWithPath: "/tmp/02.png"))

        #expect(ViewerBottomBar.positionLabel(for: first.id, in: [first, second]) == "1/2")
        #expect(ViewerBottomBar.positionLabel(for: second.id, in: [first, second]) == "2/2")
    }

    @MainActor
    @Test func detailsButtonUsesItsWholeGlassCircleAsTheHitTarget() async throws {
        var activations = 0
        let hostingView = NSHostingView(rootView: MediaDetailsButton {
            activations += 1
        })
        hostingView.frame = CGRect(x: 0, y: 0, width: 28, height: 28)

        let window = NSWindow(
            contentRect: hostingView.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        hostingView.layoutSubtreeIfNeeded()

        try click(window: window, at: CGPoint(x: 3, y: 14))
        try await Task.sleep(for: .milliseconds(20))

        #expect(activations == 1)
    }

    @MainActor
    private func click(window: NSWindow, at point: CGPoint) throws {
        let mouseDown = try #require(mouseEvent(
            type: .leftMouseDown,
            location: point,
            windowNumber: window.windowNumber,
            pressure: 1
        ))
        let mouseUp = try #require(mouseEvent(
            type: .leftMouseUp,
            location: point,
            windowNumber: window.windowNumber,
            pressure: 0
        ))
        window.sendEvent(mouseDown)
        window.sendEvent(mouseUp)
    }

    private func mouseEvent(
        type: NSEvent.EventType,
        location: CGPoint,
        windowNumber: Int,
        pressure: Float
    ) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type,
            location: location,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: pressure
        )
    }
}
