@testable import OneView
@testable import OneViewApplication
import Testing

struct ViewerChromeTests {
    @MainActor
    @Test func positionLabelFollowsTheSelectionImmediately() {
        #expect(ViewerBottomBar.positionLabel(selectedIndex: 0, count: 2) == "1/2")
        #expect(ViewerBottomBar.positionLabel(selectedIndex: 1, count: 2) == "2/2")
        #expect(ViewerBottomBar.positionLabel(selectedIndex: nil, count: 2) == "—")
        #expect(ViewerBottomBar.positionLabel(selectedIndex: 5, count: 2) == "—")
    }

    @Test func textChromeCountsVisibleWords() {
        #expect(TextDocumentWordCount.count(in: "Heading\nBold italic") == 3)
        #expect(TextDocumentWordCount.count(in: "  \n\t") == 0)
    }

    @MainActor
    @Test func oneResponsiveChromeTreeSelectsEachWidthMode() {
        #expect(ViewerBottomBarLayoutPolicy.mode(
            availableWidth: ViewerBottomBarLayoutPolicy.namedFileMinimum
        ) == .named)
        #expect(ViewerBottomBarLayoutPolicy.mode(
            availableWidth: ViewerBottomBarLayoutPolicy.namedFileMinimum - 1
        ) == .compact)
        #expect(ViewerBottomBarLayoutPolicy.mode(availableWidth: 0) == .compact)
    }

    @Test func playbackCapabilitiesChooseTheirOwningChrome() {
        #expect(ViewerPlaybackChromePolicy.placement(
            for: .discreteFrames(count: 2)
        ) == .playbackOverlay)
        #expect(ViewerPlaybackChromePolicy.placement(for: .authored) == .playbackOverlay)
        #expect(ViewerPlaybackChromePolicy.placement(for: .continuous) == .playbackOverlay)
        #expect(ViewerPlaybackChromePolicy.placement(for: nil) == .bottomBar)
    }

    @Test func videoTimeFormattingKeepsAStableClockShape() {
        #expect(PlaybackTimeFormatter.string(seconds: 0) == "0:00")
        #expect(PlaybackTimeFormatter.string(seconds: 82.9) == "1:22")
        #expect(PlaybackTimeFormatter.string(seconds: 3661) == "1:01:01")
        #expect(PlaybackTimeFormatter.string(seconds: .nan) == "0:00")
    }
}
