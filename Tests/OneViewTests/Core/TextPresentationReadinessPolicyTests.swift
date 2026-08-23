@testable import OneView
import Testing

struct TextPresentationReadinessPolicyTests {
    @Test func productionDeadlinesMatchThePresentationContract() {
        let policy = TextPresentationReadinessPolicy.production

        #expect(policy.preparationTimeout == .seconds(8))
        #expect(policy.firstExactFrameTimeout == .seconds(2))
        #expect(policy.rollbackTimeout == .milliseconds(750))
    }
}
