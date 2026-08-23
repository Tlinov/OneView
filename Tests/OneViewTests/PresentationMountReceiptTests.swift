@testable import OneView
import Testing

struct PresentationMountReceiptTests {
    @Test func firstCompletedUpdatePublishesExactlyOneMountReceipt() {
        let receipt = PresentationMountReceipt()
        var events: [String] = []

        receipt.update(
            onFirstMount: { events.append("mounted") },
            operation: { events.append("first update") }
        )
        receipt.update(
            onFirstMount: { events.append("duplicate") },
            operation: { events.append("second update") }
        )

        #expect(events == ["first update", "mounted", "second update"])
    }
}
