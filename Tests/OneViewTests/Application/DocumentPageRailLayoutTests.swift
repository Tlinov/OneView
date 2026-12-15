import CoreGraphics
@testable import OneView
@testable import OneViewApplication
import Testing

struct DocumentPageRailLayoutTests {
    @Test func hidesWhenTheWindowIsTooNarrowOrTooShortOrSinglePage() {
        #expect(DocumentPageRailLayout(
            containerSize: CGSize(width: 439, height: 800),
            pageCount: 5
        ) == nil)
        #expect(DocumentPageRailLayout(
            containerSize: CGSize(width: 800, height: 190),
            pageCount: 5
        ) == nil)
        #expect(DocumentPageRailLayout(
            containerSize: CGSize(width: 900, height: 800),
            pageCount: 1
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
            pageCount: 3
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

    @Test func restingIndicatorShowsExactTicksUpToTwentyAndCompressesLongDocuments() throws {
        #expect(DocumentPageIndicatorLayout(
            containerSize: CGSize(width: 800, height: 600),
            pageCount: 1,
            currentPage: 0
        ) == nil)
        #expect(DocumentPageIndicatorLayout(
            containerSize: CGSize(width: 300, height: 600),
            pageCount: 12,
            currentPage: 2
        ) == nil)

        let twelvePages = try #require(DocumentPageIndicatorLayout(
            containerSize: CGSize(width: 800, height: 600),
            pageCount: 12,
            currentPage: 2
        ))
        #expect(twelvePages.tickCount == 12)
        #expect(twelvePages.activeTickIndex == 2)

        let hundredStart = try #require(DocumentPageIndicatorLayout(
            containerSize: CGSize(width: 800, height: 600),
            pageCount: 100,
            currentPage: 0
        ))
        let hundredMiddle = try #require(DocumentPageIndicatorLayout(
            containerSize: CGSize(width: 800, height: 600),
            pageCount: 100,
            currentPage: 50
        ))
        let hundredEnd = try #require(DocumentPageIndicatorLayout(
            containerSize: CGSize(width: 800, height: 600),
            pageCount: 100,
            currentPage: 99
        ))
        #expect(hundredStart.tickCount == DocumentPageIndicatorLayout.maximumTickCount)
        #expect(hundredStart.activeTickIndex == 0)
        #expect(hundredMiddle.activeTickIndex == 10)
        #expect(hundredEnd.activeTickIndex == DocumentPageIndicatorLayout.maximumTickCount - 1)
    }

    @Test func pageCountFormatterSelectsAccuratePluralKeysForRussianAndEnglish() {
        #expect(DocumentPageCountFormatter.localizationKey(for: 1) == "viewer.page_count.one")
        #expect(DocumentPageCountFormatter.localizationKey(for: 2) == "viewer.page_count.few")
        #expect(DocumentPageCountFormatter.localizationKey(for: 4) == "viewer.page_count.few")
        #expect(DocumentPageCountFormatter.localizationKey(for: 5) == "viewer.page_count.many")
        #expect(DocumentPageCountFormatter.localizationKey(for: 11) == "viewer.page_count.many")
        #expect(DocumentPageCountFormatter.localizationKey(for: 12) == "viewer.page_count.many")
        #expect(DocumentPageCountFormatter.localizationKey(for: 21) == "viewer.page_count.one_compound")
        #expect(DocumentPageCountFormatter.localizationKey(for: 22) == "viewer.page_count.few")
        #expect(DocumentPageCountFormatter.localizationKey(for: 25) == "viewer.page_count.many")

        #expect(OneViewL10n.sourceString("viewer.page_count.one", preferredLanguages: ["en"]) == "%lld page")
        #expect(
            OneViewL10n.sourceString("viewer.page_count.one_compound", preferredLanguages: ["en"]) == "%lld pages"
        )
        #expect(
            OneViewL10n.sourceString("viewer.page_count.one_compound", preferredLanguages: ["ru"]) == "%lld страница"
        )
        #expect(OneViewL10n.sourceString("viewer.page_count.few", preferredLanguages: ["ru"]) == "%lld страницы")
        #expect(OneViewL10n.sourceString("viewer.page_count.many", preferredLanguages: ["ru"]) == "%lld страниц")
    }

    @Test func scrollMetricsComputeMinimalThumbPositionAndHideWhenContentFits() throws {
        let fitting = MinimalScrollMetrics(
            contentOffsetY: 0,
            contentHeight: 300,
            visibleHeight: 400
        )
        #expect(fitting.thumbFrame(trackHeight: 380) == nil)

        let top = try #require(MinimalScrollMetrics(
            contentOffsetY: 0,
            contentHeight: 1600,
            visibleHeight: 400
        ).thumbFrame(trackHeight: 400))
        #expect(top.height == 100)
        #expect(top.offsetY == 0)

        let bottom = try #require(MinimalScrollMetrics(
            contentOffsetY: 1200,
            contentHeight: 1600,
            visibleHeight: 400
        ).thumbFrame(trackHeight: 400))
        #expect(bottom.height == 100)
        #expect(bottom.offsetY == 300)

        let hugeDocument = try #require(MinimalScrollMetrics(
            contentOffsetY: 0,
            contentHeight: 50000,
            visibleHeight: 400
        ).thumbFrame(trackHeight: 400, minimumThumbHeight: 28))
        #expect(hugeDocument.height == 28)
    }

    @MainActor
    @Test func scrollIndicatorActivatesOnUserScrollAndAutoFades() async throws {
        let model = DocumentScrollIndicatorModel(fadeDelay: .milliseconds(40))
        let scrollable = MinimalScrollMetrics(contentOffsetY: 0, contentHeight: 2000, visibleHeight: 500)
        model.update(scrollable, userScrolled: false)
        #expect(model.metrics == scrollable)
        #expect(!model.isScrollingActive)

        model.update(
            MinimalScrollMetrics(contentOffsetY: 320, contentHeight: 2000, visibleHeight: 500),
            userScrolled: true
        )
        #expect(model.isScrollingActive)

        try await Task.sleep(for: .milliseconds(90))
        #expect(!model.isScrollingActive)
    }
}
