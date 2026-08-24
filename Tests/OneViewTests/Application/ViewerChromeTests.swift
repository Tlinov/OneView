import Foundation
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

    @MainActor
    @Test func savedTextDoesNotKeepAnInactiveFloatingControl() {
        #expect(!TextDocumentCanvas.showsSaveControl(for: .saved))
        #expect(TextDocumentCanvas.showsSaveControl(for: .modified))
        #expect(TextDocumentCanvas.showsSaveControl(for: .saving))
        #expect(TextDocumentCanvas.showsSaveControl(for: .failed("Write failed")))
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
            availableWidth: ViewerBottomBarLayoutPolicy.compactMinimum - 1,
            hasInnerNavigation: true
        ) == .minimal)
        #expect(ViewerBottomBarLayoutPolicy.mode(
            availableWidth: ViewerBottomBarLayoutPolicy.namedFileMinimum,
            hasInnerNavigation: false
        ) == .namedExpanded)
        #expect(ViewerBottomBarLayoutPolicy.mode(
            availableWidth: ViewerBottomBarLayoutPolicy.namedFileMinimum - 1,
            hasInnerNavigation: false
        ) == .compact)
    }
}
