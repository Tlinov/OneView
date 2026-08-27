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
            availableWidth: ViewerBottomBarLayoutPolicy.namedExpandedMinimum,
            hasInnerNavigation: true
        ) == .namedExpanded)
        #expect(ViewerBottomBarLayoutPolicy.mode(
            availableWidth: ViewerBottomBarLayoutPolicy.namedExpandedMinimum - 1,
            hasInnerNavigation: true
        ) == .namedCompact)
        #expect(ViewerBottomBarLayoutPolicy.mode(
            availableWidth: ViewerBottomBarLayoutPolicy.namedCompactMinimum - 1,
            hasInnerNavigation: true
        ) == .compact)
        #expect(ViewerBottomBarLayoutPolicy.mode(
            availableWidth: 0,
            hasInnerNavigation: true
        ) == .compact)
        #expect(ViewerBottomBarLayoutPolicy.mode(
            availableWidth: ViewerBottomBarLayoutPolicy.namedFileMinimum,
            hasInnerNavigation: false
        ) == .namedExpanded)
        #expect(ViewerBottomBarLayoutPolicy.mode(
            availableWidth: ViewerBottomBarLayoutPolicy.namedFileMinimum - 1,
            hasInnerNavigation: false
        ) == .compact)
    }

    @MainActor
    @Test func continuousVideoPlaybackBelongsToItsNativeSurface() {
        #expect(ViewerBottomBar.hasCustomPlaybackControls(.discreteFrames(count: 2)))
        #expect(ViewerBottomBar.hasCustomPlaybackControls(.authored))
        #expect(!ViewerBottomBar.hasCustomPlaybackControls(.continuous))
        #expect(!ViewerBottomBar.hasCustomPlaybackControls(nil))
    }
}
