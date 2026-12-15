import AppKit
import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

@Suite(.serialized, .requiresDesktop)
struct OneViewApplicationLaunchIntegrationTests {
    @MainActor
    @Test func firstOpenAfterAnEmptyLaunchTracksThePendingTarget() async throws {
        let url = URL(fileURLWithPath: "/tmp/oneview-first-running-open.png")
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: LaunchRasterDecoder()),
            presentationResolver: presentationResolverFixture(.raster)
        )
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))

        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )
        let window = try #require(application.windows.first {
            !existingWindows.contains(ObjectIdentifier($0))
        })
        defer {
            window.orderOut(nil)
            window.close()
        }
        #expect(viewer.isEmptyForLaunchTest)

        delegate.application(application, open: [url])

        #expect(viewer.isEmptyForLaunchTest)
        #expect(viewer.pendingAssetURLForLaunchTest == url)
        #expect(window.title == url.lastPathComponent)
        try await expectHostedImage(viewer: viewer, window: window)
    }

    @MainActor
    @Test func firstOpenKeepsTheCommittedEmptySurfaceUntilMediaIsReady() async throws {
        let url = URL(fileURLWithPath: "/tmp/oneview-first-running-open-blocked.png")
        let gate = LaunchDecodeGate()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ControlledLaunchRasterDecoder(gate: gate)),

            presentationResolver: presentationResolverFixture(.raster)
        )
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))

        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )
        let window = try #require(application.windows.first {
            !existingWindows.contains(ObjectIdentifier($0))
        })
        defer {
            window.orderOut(nil)
            window.close()
        }
        #expect(window.isVisible)
        #expect(viewer.isEmptyForLaunchTest)

        delegate.application(application, open: [url])
        await gate.waitUntilStarted()

        #expect(viewer.isEmptyForLaunchTest)

        await gate.release()
        try await expectHostedImage(viewer: viewer, window: window)
    }

    @MainActor
    @Test func firstFileReopensAHiddenWindowOnlyAfterItsContentIsReady() async throws {
        let url = URL(fileURLWithPath: "/tmp/oneview-hidden-first-open.png")
        let gate = LaunchDecodeGate()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ControlledLaunchRasterDecoder(gate: gate)),
            presentationResolver: presentationResolverFixture(.raster)
        )
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))

        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )
        let window = try #require(application.windows.first {
            !existingWindows.contains(ObjectIdentifier($0))
        })
        defer {
            window.orderOut(nil)
            window.close()
        }
        window.orderOut(nil)
        #expect(!window.isVisible)

        delegate.application(application, open: [url])
        await gate.waitUntilStarted()

        #expect(viewer.isEmptyForLaunchTest)
        #expect(viewer.pendingAssetURLForLaunchTest == url)
        #expect(!window.isVisible)

        await gate.release()
        try await expectHostedImage(viewer: viewer, window: window)
        #expect(window.isVisible)
    }

    @MainActor
    @Test func hiddenWindowWaitsForTheExactNewAssetInsteadOfPresentingTheOldCommit() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-hidden-replacement-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = directory.appendingPathComponent("01.png")
        let secondURL = directory.appendingPathComponent("02.png")
        try Data().write(to: firstURL)
        try Data().write(to: secondURL)
        let gate = LaunchDecodeGate()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: SelectivelyControlledLaunchRasterDecoder(
                blockedURL: secondURL,
                gate: gate
            )),
            presentationResolver: presentationResolverFixture(.raster)
        )
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))

        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )
        let window = try #require(application.windows.first {
            !existingWindows.contains(ObjectIdentifier($0))
        })
        defer {
            window.orderOut(nil)
            window.close()
        }
        delegate.application(application, open: [firstURL])
        try await expectHostedImage(viewer: viewer, window: window, assetURL: firstURL)

        window.orderOut(nil)
        delegate.application(application, open: [secondURL])
        await gate.waitUntilStarted()

        #expect(viewer.readyAssetURLForLaunchTest == firstURL)
        #expect(viewer.coldPendingAsset == nil)
        #expect(!window.isVisible)
        #expect(window.title == firstURL.lastPathComponent)

        await gate.release()
        try await waitUntil {
            window.contentView?.layoutSubtreeIfNeeded()
            guard let imageView = findLaunchImageView(in: window.contentView) else { return false }
            return viewer.readyAssetURLForLaunchTest == secondURL
                && viewer.pendingCandidate == nil
                && imageView.assetURL == secondURL
                && imageView.window === window
                && imageView.displayedImage != nil
                && imageView.layer?.contents != nil
                && window.isVisible
        }
    }

    @MainActor
    @Test func hiddenWindowWaitsForAReloadOfTheSameChangedFile() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-hidden-reload-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([1]).write(to: url)
        let gate = LaunchDecodeGate()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ReloadControlledLaunchRasterDecoder(gate: gate)),

            presentationResolver: presentationResolverFixture(.raster)
        )
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))

        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )
        let window = try #require(application.windows.first {
            !existingWindows.contains(ObjectIdentifier($0))
        })
        defer {
            window.orderOut(nil)
            window.close()
        }
        delegate.application(application, open: [url])
        try await waitUntil {
            viewer.readyAssetURLForLaunchTest == url && window.isVisible
        }

        window.orderOut(nil)
        try Data([1, 2]).write(to: url)
        delegate.application(application, open: [url])
        await gate.waitUntilStarted()

        #expect(!window.isVisible)

        await gate.release()
        try await waitUntil {
            viewer.readyAssetURLForLaunchTest == url
                && viewer.pendingAssetURLForLaunchTest == nil
                && window.isVisible
        }
    }

    @MainActor
    @Test func coldOpenOfARealSVGCommitsAMountedCanvasInsteadOfAQuickLookFailure() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-cold-open-\(UUID().uuidString).svg")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg"
                 width="900" height="600" viewBox="0 0 900 600">
              <rect width="900" height="600" fill="#ff375f"/>
              <path d="M 80 300 L 820 300" stroke="#ffffff" stroke-width="24"/>
            </svg>
            """.utf8
        ).write(to: url)

        let viewer = ViewerModel()
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))

        delegate.application(application, open: [url])
        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )
        let window = try #require(application.windows.first {
            !existingWindows.contains(ObjectIdentifier($0))
        })
        defer {
            window.orderOut(nil)
            window.close()
        }

        try await waitUntil {
            window.contentView?.layoutSubtreeIfNeeded()
            return viewer.svgAssetURLForLaunchTest == url
                && findLaunchSVGCanvas(in: window.contentView)?.window === window
                && window.isVisible
        }
        if viewer.svgPresentationForLaunchTest == nil {
            Issue.record("SVG presentation did not commit: \(viewer.launchStateDescription)")
        }
        let presentation = try #require(viewer.svgPresentationForLaunchTest)
        #expect(try await presentation.runtimeState().ready)
        #expect(presentation.source.sourceGeometry == .points(CGSize(width: 900, height: 600)))
    }

    @MainActor
    @Test func coldFailurePresentsACompactReadableResultInsteadOfLeavingTheAppHidden() async throws {
        let url = URL(fileURLWithPath: "/tmp/oneview-cold-failure.unsupported")
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: FailingLaunchRasterDecoder()),

            presentationResolver: presentationResolverFixture(.raster)
        )
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))

        delegate.application(application, open: [url])
        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )
        let window = try #require(application.windows.first {
            !existingWindows.contains(ObjectIdentifier($0))
        })
        defer {
            window.orderOut(nil)
            window.close()
        }

        try await waitUntil {
            viewer.failedAssetURLForLaunchTest == url && window.isVisible
        }
        let failureEvidence = try #require(OneViewRuntimeVerification.accessibilityElement(
            identifier: "viewer.coldFailure",
            in: window
        ))
        #expect(failureEvidence.treeValues.contains(url.lastPathComponent))
        #expect(failureEvidence.treeValues.contains(
            PresentationPreparationError.unsupported.localizedDescription
        ))
        #expect(
            window.contentRect(forFrameRect: window.frame).size
                == ViewerPresentationGeometryController.emptyContentSize
        )
    }
}

extension OneViewApplicationLaunchIntegrationTests {
    @MainActor
    @Test func coldOpenCommitsTheFileBeforeTheFirstVisibleFrame() async throws {
        let url = URL(fileURLWithPath: "/tmp/oneview-cold-open.png")
        let gate = LaunchDecodeGate()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: ControlledLaunchRasterDecoder(gate: gate)),
            presentationResolver: presentationResolverFixture(.raster)
        )
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))

        delegate.application(application, open: [url])
        #expect(viewer.isEmptyForLaunchTest)

        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )
        let window = try #require(application.windows.first {
            !existingWindows.contains(ObjectIdentifier($0))
        })
        defer {
            window.orderOut(nil)
            window.close()
        }

        #expect(viewer.isEmptyForLaunchTest)
        #expect(viewer.pendingAssetURLForLaunchTest == url)
        #expect(viewer.coldPendingAsset?.url == url)
        #expect(window.title == url.lastPathComponent)
        await gate.waitUntilStarted()
        #expect(!window.isVisible)

        await gate.release()
        try await expectHostedImage(viewer: viewer, window: window)
        #expect(window.isVisible)
        #expect(
            window.contentRect(forFrameRect: window.frame).size
                != ViewerPresentationGeometryController.emptyContentSize
        )
    }

    @MainActor
    @Test func openingAnotherFileWhileWindowIsVisibleOpensANewWindow() async throws {
        let firstURL = URL(fileURLWithPath: "/tmp/oneview-multi-first.png")
        let secondURL = URL(fileURLWithPath: "/tmp/oneview-multi-second.png")
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: LaunchRasterDecoder()),
            presentationResolver: presentationResolverFixture(.raster)
        )
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))

        delegate.application(application, open: [firstURL])
        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )
        let firstWindow = try #require(application.windows.first {
            !existingWindows.contains(ObjectIdentifier($0))
        })
        var secondWindow: NSWindow?
        defer {
            secondWindow?.orderOut(nil)
            secondWindow?.close()
            firstWindow.orderOut(nil)
            firstWindow.close()
        }
        try await expectHostedImage(viewer: viewer, window: firstWindow, assetURL: firstURL)

        let windowsAfterFirst = Set(application.windows.map(ObjectIdentifier.init))
        delegate.application(application, open: [secondURL])
        let openedSecondWindow = try #require(application.windows.first {
            !windowsAfterFirst.contains(ObjectIdentifier($0))
        })
        secondWindow = openedSecondWindow
        #expect(openedSecondWindow !== firstWindow)
        #expect(delegate.allWindowCoordinators.count == 2)
        let secondCoordinator = try #require(delegate.allWindowCoordinators.last)
        try await expectHostedImage(
            viewer: secondCoordinator.viewer,
            window: openedSecondWindow,
            assetURL: secondURL
        )
        #expect(firstWindow.isVisible)
        #expect(viewer.readyAssetURLForLaunchTest == firstURL)

        openedSecondWindow.orderOut(nil)
        openedSecondWindow.close()
        secondWindow = nil
        #expect(delegate.allWindowCoordinators.count == 1)
    }
}
