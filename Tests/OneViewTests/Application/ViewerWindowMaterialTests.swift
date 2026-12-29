import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

@MainActor
struct ViewerWindowMaterialTests {
    @Test func initialFileStagesAtWindowSizeWithoutLayingOutAnEmptyViewer() throws {
        let coordinator = ViewerWindowCoordinator(
            viewer: ViewerModel(),
            controls: ViewerControls(),
            presentationTraceChannel: nil
        )
        let window = coordinator.viewerWindow(prepareToOpen: true)
        defer { window.close() }
        let container = try #require(coordinator.windowMaterial?.contentView)
        let staging = try #require(coordinator.preparationHostView)
        #expect(staging.window === window)
        #expect(staging.frame == container.bounds)
        #expect(staging.frame.width > 0 && staging.frame.height > 0)
        #expect(container.subviews.last === staging)
        #expect(coordinator.viewerWindow() === window)
        #expect(!window.isVisible)
    }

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
        let glass = try #require(window.contentView as? NSGlassEffectView)
        #expect(glass.style == .regular)
        #expect(glass.contentView != nil)
        #expect(coordinator.windowMaterial?.glassView === glass)
        #expect(glass.contentView?.subviews.last !== coordinator.preparationHostView)
    }

    @Test func fullScreenTransitionHasAStableSystemMaterialBeforeTheDesktopDisappears() throws {
        let coordinator = ViewerWindowCoordinator(
            viewer: ViewerModel(),
            controls: ViewerControls(),
            presentationTraceChannel: nil
        )
        let window = coordinator.viewerWindow()
        defer { window.close() }
        let material = try #require(coordinator.windowMaterial)

        #expect(material.phase == .windowed)
        #expect(material.fullScreenBackdrop.isHidden)
        #expect(material.fullScreenBackdrop.material == .fullScreenUI)
        #expect(material.fullScreenBackdrop.blendingMode == .withinWindow)
        #expect(material.contentView.subviews.first === material.fullScreenBackdrop)

        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        #expect(material.phase == .enteringFullScreen)
        #expect(!material.fullScreenBackdrop.isHidden)

        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        #expect(material.phase == .fullScreen)
        #expect(!material.fullScreenBackdrop.isHidden)

        NotificationCenter.default.post(name: NSWindow.willExitFullScreenNotification, object: window)
        #expect(material.phase == .exitingFullScreen)
        #expect(!material.fullScreenBackdrop.isHidden)

        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        #expect(material.phase == .windowed)
        #expect(material.fullScreenBackdrop.isHidden)
    }

    @Test func failedFullScreenTransitionsRestoreTheMaterialForTheActualWindowState() throws {
        let coordinator = ViewerWindowCoordinator(
            viewer: ViewerModel(),
            controls: ViewerControls(),
            presentationTraceChannel: nil
        )
        let window = coordinator.viewerWindow()
        defer { window.close() }
        let material = try #require(coordinator.windowMaterial)

        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        window.delegate?.windowDidFailToEnterFullScreen?(window)
        #expect(material.phase == .windowed)
        #expect(material.fullScreenBackdrop.isHidden)

        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        NotificationCenter.default.post(name: NSWindow.willExitFullScreenNotification, object: window)
        window.delegate?.windowDidFailToExitFullScreen?(window)
        #expect(material.phase == .fullScreen)
        #expect(!material.fullScreenBackdrop.isHidden)
    }

    @Test func textWindowRevealsMoreOfTheSameMaterialTowardTheBottom() {
        #expect(TextViewerWindowBackground.topOpacity > TextViewerWindowBackground.middleOpacity)
        #expect(TextViewerWindowBackground.middleOpacity > TextViewerWindowBackground.bottomOpacity)
        #expect(TextViewerWindowBackground.bottomOpacity > 0)
    }
}
