import Foundation
@testable import Imagen
import Testing

struct ViewerChromeTests {
    @MainActor
    @Test func positionLabelFollowsTheSelectionImmediately() {
        #expect(ViewerBottomBar.positionLabel(selectedIndex: 0, count: 2) == "1/2")
        #expect(ViewerBottomBar.positionLabel(selectedIndex: 1, count: 2) == "2/2")
        #expect(ViewerBottomBar.positionLabel(selectedIndex: nil, count: 2) == "—")
        #expect(ViewerBottomBar.positionLabel(selectedIndex: 5, count: 2) == "—")
    }
}
