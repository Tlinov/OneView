import CoreGraphics
@testable import OneView
@testable import OneViewApplication
import Testing

struct DocumentPageRailLayoutTests {
    @Test func hidesWhenTheWindowIsTooNarrowOrTooShort() {
        #expect(DocumentPageRailLayout(
            containerSize: CGSize(width: 499, height: 800),
            pageCount: 5
        ) == nil)
        #expect(DocumentPageRailLayout(
            containerSize: CGSize(width: 800, height: 220),
            pageCount: 5
        ) == nil)
    }

    @Test func scalesDownContinuouslyInAMediumWindow() throws {
        let compact = try #require(DocumentPageRailLayout(
            containerSize: CGSize(width: 520, height: 800),
            pageCount: 5
        ))
        let regular = try #require(DocumentPageRailLayout(
            containerSize: CGSize(width: 900, height: 800),
            pageCount: 5
        ))

        #expect(compact.railWidth < regular.railWidth)
        #expect(compact.previewSize.width < regular.previewSize.width)
        #expect(compact.railHeight < regular.railHeight)
    }

    @Test func shortDocumentsUseOnlyTheirContentHeight() throws {
        let layout = try #require(DocumentPageRailLayout(
            containerSize: CGSize(width: 1200, height: 1400),
            pageCount: 5
        ))
        let availableHeight = 1400
            - DocumentPageRailLayout.topClearance
            - DocumentPageRailLayout.bottomClearance

        #expect(layout.railHeight < availableHeight / 2)
    }

    @Test func longDocumentsCapTheRailAtTheAvailableHeight() throws {
        let container = CGSize(width: 1200, height: 800)
        let layout = try #require(DocumentPageRailLayout(
            containerSize: container,
            pageCount: 100
        ))

        #expect(layout.railHeight == container.height
            - DocumentPageRailLayout.topClearance
            - DocumentPageRailLayout.bottomClearance)
    }
}
