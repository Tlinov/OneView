import Foundation
@testable import Imagen
import Testing

struct ViewerChromeTests {
    @MainActor
    @Test func positionLabelFollowsTheVisibleAssetRatherThanPendingSelection() {
        let first = ImageAsset(url: URL(fileURLWithPath: "/tmp/01.png"))
        let second = ImageAsset(url: URL(fileURLWithPath: "/tmp/02.png"))

        #expect(ViewerBottomBar.positionLabel(for: first.id, in: [first, second]) == "1/2")
        #expect(ViewerBottomBar.positionLabel(for: second.id, in: [first, second]) == "2/2")
    }
}
