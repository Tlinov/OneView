import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

extension OneViewApplicationLaunchIntegrationTests {
    @MainActor
    @Test func coldPasswordProtectedPDFRevealsWindowForPromptAndFitsAfterUnlock() async throws {
        let url = try PDFPresentationIntegrationTests().makeLockedDocument()
        defer { try? FileManager.default.removeItem(at: url) }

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
            viewer.pdfPasswordPrompt.fileName == url.lastPathComponent && window.isVisible
        }
        viewer.pdfPasswordPrompt.submit("secret")

        try await waitUntil {
            window.contentView?.layoutSubtreeIfNeeded()
            guard case let .presented(asset, .pdf) = viewer.state else { return false }
            return asset.url == url.standardizedFileURL
                && viewer.pendingCandidate == nil
                && window.isVisible
        }
    }

    @MainActor
    @Test func hiddenWindowRevealsReplacementFailureWhenNewFileFailsToOpen() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-hidden-failure-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let goodURL = directory.appendingPathComponent("good.png")
        let badURL = directory.appendingPathComponent("bad.png")
        try Data().write(to: goodURL)
        try Data().write(to: badURL)

        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: SelectiveFailureLaunchRasterDecoder(failingURL: badURL)),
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

        delegate.application(application, open: [goodURL])
        try await expectHostedImage(viewer: viewer, window: window, assetURL: goodURL)

        window.orderOut(nil)
        #expect(!window.isVisible)

        delegate.application(application, open: [badURL])
        try await waitUntil {
            viewer.replacementFailure?.asset.url == badURL.standardizedFileURL && window.isVisible
        }
    }

    @MainActor
    @Test func openingAnotherFileKeepsSecondaryWindowHiddenUntilItsContentIsReady() async throws {
        let firstURL = URL(fileURLWithPath: "/tmp/oneview-secondary-first.png")
        let secondURL = URL(fileURLWithPath: "/tmp/oneview-secondary-second.png")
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
        await gate.waitUntilStarted()
        #expect(!openedSecondWindow.isVisible)

        await gate.release()
        let secondCoordinator = try #require(delegate.allWindowCoordinators.last)
        try await expectHostedImage(
            viewer: secondCoordinator.viewer,
            window: openedSecondWindow,
            assetURL: secondURL
        )
        #expect(openedSecondWindow.isVisible)
        #expect(
            openedSecondWindow.contentRect(forFrameRect: openedSecondWindow.frame).size
                != ViewerPresentationGeometryController.emptyContentSize
        )
    }
}

private struct SelectiveFailureLaunchRasterDecoder: RasterDecoder {
    let failingURL: URL

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        if url.standardizedFileURL == failingURL.standardizedFileURL {
            throw PresentationPreparationError.unreadable
        }
        return try await LaunchRasterDecoder().decode(
            url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize
        )
    }
}
