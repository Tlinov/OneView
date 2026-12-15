import AppKit
import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing

struct ViewerChromeTests {
    @MainActor
    @Test func positionLabelUsesTheAcceptedFileContext() {
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/accepted.png"))
        let first = ViewerModel.VisibleFileContext(
            asset: asset,
            browsingSessionID: UUID(),
            catalogIndex: 0,
            catalogCount: 2
        )
        let second = ViewerModel.VisibleFileContext(
            asset: asset,
            browsingSessionID: UUID(),
            catalogIndex: 1,
            catalogCount: 2
        )
        let unresolved = ViewerModel.VisibleFileContext(
            asset: asset,
            browsingSessionID: UUID(),
            catalogIndex: nil,
            catalogCount: 2
        )

        #expect(ViewerFileHeader.positionLabel(context: first) == OneViewL10n.string("viewer.file_position", 1, 2))
        #expect(ViewerFileHeader.positionLabel(context: second) == OneViewL10n.string("viewer.file_position", 2, 2))
        #expect(ViewerFileHeader.positionLabel(context: unresolved) == nil)
        #expect(ViewerFileHeader.positionLabel(context: nil) == nil)
        #expect(ViewerFileHeader.compactPositionLabel(context: first) == "1/2")
        #expect(ViewerFileHeader.compactPositionLabel(context: second) == "2/2")
        #expect(ViewerFileHeader.compactPositionLabel(context: unresolved) == nil)
        #expect(ViewerFileHeader.compactPositionLabel(context: nil) == nil)
    }

    @Test func textChromeCountsVisibleWords() {
        #expect(TextDocumentWordCount.count(in: "Heading\nBold italic") == 3)
        #expect(TextDocumentWordCount.count(in: "  \n\t") == 0)
    }

    @MainActor
    @Test func aSingleFileDoesNotShowAnAmbiguousOneOfOneCounter() {
        let context = ViewerModel.VisibleFileContext(
            asset: ImageAsset(url: URL(fileURLWithPath: "/tmp/only.pdf")),
            browsingSessionID: UUID(),
            catalogIndex: 0,
            catalogCount: 1
        )
        #expect(ViewerFileHeader.positionLabel(context: context) == nil)
        #expect(ViewerFileHeader.compactPositionLabel(context: context) == nil)
    }

    @Test func playbackCapabilitiesChooseTheirOwningChrome() {
        #expect(ViewerPlaybackChromePolicy.placement(
            for: .discreteFrames(count: 2)
        ) == .playbackOverlay)
        #expect(ViewerPlaybackChromePolicy.placement(for: .authored) == .playbackOverlay)
        #expect(ViewerPlaybackChromePolicy.placement(for: .continuous) == .playbackOverlay)
        #expect(ViewerPlaybackChromePolicy.placement(for: nil) == .none)
    }

    @Test func videoTimeFormattingKeepsAStableClockShape() {
        #expect(PlaybackTimeFormatter.string(seconds: 0) == "0:00")
        #expect(PlaybackTimeFormatter.string(seconds: 82.9) == "1:22")
        #expect(PlaybackTimeFormatter.string(seconds: 3661) == "1:01:01")
        #expect(PlaybackTimeFormatter.string(seconds: .nan) == "0:00")
    }

    @MainActor
    @Test func edgeTrackerResolvesZonesWithHysteresisAndCornerProtection() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)

        #expect(ViewerEdgeChromeTracker.zones(
            for: CGPoint(x: 400, y: 300),
            in: bounds,
            current: [],
            hasBottom: true,
            hasLeading: true
        ).isEmpty)

        // Top edge enter and hold hysteresis
        #expect(ViewerEdgeChromeTracker.zones(
            for: CGPoint(x: 400, y: 556),
            in: bounds,
            current: [],
            hasBottom: true,
            hasLeading: true
        ) == [.top])
        #expect(ViewerEdgeChromeTracker.zones(
            for: CGPoint(x: 400, y: 540),
            in: bounds,
            current: [.top],
            hasBottom: true,
            hasLeading: true
        ) == [.top])
        #expect(ViewerEdgeChromeTracker.zones(
            for: CGPoint(x: 400, y: 530),
            in: bounds,
            current: [.top],
            hasBottom: true,
            hasLeading: true
        ).isEmpty)

        // Top-left corner reveals top chrome without triggering leading page rail
        #expect(ViewerEdgeChromeTracker.zones(
            for: CGPoint(x: 20, y: 575),
            in: bounds,
            current: [],
            hasBottom: true,
            hasLeading: true
        ) == [.top])

        // Bottom and leading edges respond only when supported by the presentation
        #expect(ViewerEdgeChromeTracker.zones(
            for: CGPoint(x: 400, y: 30),
            in: bounds,
            current: [],
            hasBottom: false,
            hasLeading: false
        ).isEmpty)
        #expect(ViewerEdgeChromeTracker.zones(
            for: CGPoint(x: 400, y: 30),
            in: bounds,
            current: [],
            hasBottom: true,
            hasLeading: false
        ) == [.bottom])
        #expect(ViewerEdgeChromeTracker.zones(
            for: CGPoint(x: 24, y: 300),
            in: bounds,
            current: [],
            hasBottom: false,
            hasLeading: true
        ) == [.leading])
    }

    @MainActor
    @Test func edgeTrackerHoldsLeadingZoneAcrossPageDrawerWidth() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        #expect(ViewerEdgeChromeTracker.zones(
            for: CGPoint(x: 40, y: 300),
            in: bounds,
            current: [],
            hasBottom: false,
            hasLeading: true
        ).isEmpty)
        #expect(ViewerEdgeChromeTracker.zones(
            for: CGPoint(x: 185, y: 300),
            in: bounds,
            current: [],
            hasBottom: false,
            hasLeading: true
        ).isEmpty)
        #expect(ViewerEdgeChromeTracker.zones(
            for: CGPoint(x: 185, y: 300),
            in: bounds,
            current: [.leading],
            hasBottom: false,
            hasLeading: true
        ) == [.leading])
        #expect(ViewerEdgeChromeTracker.zones(
            for: CGPoint(x: 230, y: 300),
            in: bounds,
            current: [.leading],
            hasBottom: false,
            hasLeading: true
        ).isEmpty)
    }

    @MainActor
    @Test func leadingPageChromeShowsRestingIndicatorThenDrawerOnHover() {
        let asset = ImageAsset(url: URL(fileURLWithPath: "/tmp/multipage.tiff"))
        let image = makeSolidTestImage()
        let container = RasterContainer(
            sourceGeometry: .pixels(CGSize(width: 100, height: 100)),
            formatName: "TIFF",
            frameCount: 4,
            temporalModel: .pages(count: 4)
        )
        let frame = RasterFrame(image: image, index: 0, duration: nil)
        let decode = RasterDecode(container: container, frame: frame)
        let presentation = PreparedPresentation.raster(
            RasterPresentation(decode: decode, playbackSession: RasterPlaybackSession(autoplay: false))
        )
        let state = ViewerModel.State.presented(asset, presentation)

        var chrome = ViewerChromeState()
        #expect(chrome.hasLeadingPageRail(for: state))
        #expect(chrome.showsLeadingPageIndicator(for: state))
        #expect(!chrome.showsLeadingChrome(for: state))

        chrome.hoveredZones = [.leading]
        #expect(!chrome.showsLeadingPageIndicator(for: state))
        #expect(chrome.showsLeadingChrome(for: state))

        chrome.hoveredZones = []
        #expect(chrome.showsLeadingPageIndicator(for: state))
        #expect(!chrome.showsLeadingChrome(for: state))
    }

    @MainActor
    @Test func edgeTrackerInstallsTrackingAreaOwnerHandlingAppKitMouseSelectors() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let contentView = try #require(window.contentView)
        let viewer = ViewerModel()
        let tracker = ViewerEdgeChromeTracker(window: window, viewer: viewer)

        let trackingArea = try #require(contentView.trackingAreas.last)
        let owner = try #require(trackingArea.owner as? NSResponder)
        for selector in [
            #selector(NSResponder.mouseEntered(with:)),
            #selector(NSResponder.mouseMoved(with:)),
            #selector(NSResponder.mouseExited(with:)),
        ] {
            #expect(owner.responds(to: selector))
        }

        viewer.setHoveredChromeZones([.top])
        try owner.mouseEntered(with: makeEnterExitEvent(.mouseEntered, windowNumber: window.windowNumber))
        #expect(viewer.chromeState.hoveredZones.isEmpty)

        viewer.setHoveredChromeZones([.top])
        try owner.mouseMoved(with: makeMouseMovedEvent(windowNumber: window.windowNumber))
        #expect(viewer.chromeState.hoveredZones.isEmpty)

        viewer.setHoveredChromeZones([.top])
        try owner.mouseExited(with: makeEnterExitEvent(.mouseExited, windowNumber: window.windowNumber))
        #expect(viewer.chromeState.hoveredZones.isEmpty)

        tracker.invalidate()
        #expect(!contentView.trackingAreas.contains(trackingArea))
    }

    private func makeMouseMovedEvent(windowNumber: Int) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: .mouseMoved,
            location: NSPoint(x: 100, y: 100),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 0,
            pressure: 0
        ))
    }

    private func makeEnterExitEvent(_ type: NSEvent.EventType, windowNumber: Int) throws -> NSEvent {
        try #require(NSEvent.enterExitEvent(
            with: type,
            location: NSPoint(x: 100, y: 100),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: windowNumber,
            context: nil,
            eventNumber: 0,
            trackingNumber: 0,
            userData: nil
        ))
    }

    private func makeSolidTestImage() -> CGImage {
        let context = CGContext(
            data: nil,
            width: 8,
            height: 8,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        return context.makeImage()!
    }
}
