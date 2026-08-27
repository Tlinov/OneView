import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

@MainActor
struct ViewerWindowMaterialTests {
    @Test func viewerWindowOwnsOneNativeLiquidGlassSurface() throws {
        let coordinator = ViewerWindowCoordinator(
            viewer: ViewerModel(),
            controls: ViewerControls(),
            presentationTraceChannel: nil
        )
        let window = coordinator.viewerWindow()
        defer { window.close() }

        #expect(!window.isOpaque)
        #expect(window.backgroundColor.alphaComponent == 0)
        let glass = try #require(window.contentView?.subviews.first as? NSGlassEffectView)
        #expect(glass.style == .regular)
        #expect(glass.contentView != nil)
    }

    @Test func textWindowRevealsMoreOfTheSameMaterialTowardTheBottom() {
        #expect(TextViewerWindowBackground.topOpacity > TextViewerWindowBackground.middleOpacity)
        #expect(TextViewerWindowBackground.middleOpacity > TextViewerWindowBackground.bottomOpacity)
        #expect(TextViewerWindowBackground.bottomOpacity > 0)
    }
}
