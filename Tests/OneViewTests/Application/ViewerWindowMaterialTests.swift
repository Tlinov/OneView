import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

@MainActor
struct ViewerWindowMaterialTests {
    @Test func viewerWindowOwnsOneBehindWindowSystemMaterial() throws {
        let coordinator = ViewerWindowCoordinator(
            viewer: ViewerModel(),
            controls: ViewerControls(),
            presentationTraceChannel: nil
        )
        let window = coordinator.viewerWindow()
        defer { window.close() }

        #expect(!window.isOpaque)
        #expect(window.backgroundColor.alphaComponent == 0)
        let material = try #require(window.contentView?.subviews.first as? NSVisualEffectView)
        #expect(material.material == .underWindowBackground)
        #expect(material.blendingMode == .behindWindow)
        #expect(material.state == .followsWindowActiveState)
    }

    @Test func textWindowRevealsMoreOfTheSameMaterialTowardTheBottom() {
        #expect(TextViewerWindowBackground.topOpacity > TextViewerWindowBackground.middleOpacity)
        #expect(TextViewerWindowBackground.middleOpacity > TextViewerWindowBackground.bottomOpacity)
        #expect(TextViewerWindowBackground.bottomOpacity > 0)
    }
}
