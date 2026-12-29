import AppKit
import CoreText
import Foundation
@testable import OneView
@testable import OneViewApplication
import PDFKit
import Testing

extension PDFPresentationIntegrationTests {
    @MainActor
    @Test func memoryPressureDefersReloadWithoutWaitingForAnotherFileEvent() async throws {
        let url = try makeOutlinedDocument()
        let replacement = try makeOutlinedDocument(thirdPageHeight: 560)
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: replacement)
        }
        let limit = 128 * 1024 * 1024
        let budget = PresentationMemoryBudget(maximumRetainedBytes: limit, maximumTransientBytes: limit)
        let source = try await PDFPreparedSource.load(url, memoryBudget: budget)
        let reader = try await PDFPresentationController.load(
            source, pageIndex: 0, liveReloadSettleDelay: .seconds(10), firstFrameReadiness: { _, _, _ in }
        )
        defer { reader.invalidate() }
        try await reader.prepare()
        reader.activate()
        try Data(contentsOf: replacement).write(to: url, options: .atomic)
        let blocker = try await budget.acquireReservation(cost: limit, priority: .visible)
        reader.scheduleLiveReloadEvaluation()
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await budget.snapshot().waitingReservations == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await budget.snapshot().waitingReservations == 1)
        await budget.handleMemoryPressure()
        await budget.releaseReservation(blocker)
        await reader.liveReloadTask?.value
        #expect(reader.pageCount == 3)
        #expect(await budget.snapshot().reservedBytes == 0)
    }

    @MainActor
    @Test func monitorIgnoresSiblingsAndBoundsRepeatedWritesToTheTarget() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("paper.pdf")
        let log = directory.appendingPathComponent("other.log")
        let data = Data("ABC".utf8)
        try data.write(to: file)
        var notifications = 0
        let monitor = PDFFileChangeMonitor(url: file, settleDelay: .milliseconds(40)) { notifications += 1 }
        defer { monitor.invalidate() }
        try data.write(to: log, options: .atomic)
        try await Task.sleep(for: .milliseconds(150))
        #expect(notifications == 0)
        try data.write(to: file, options: .atomic)
        for _ in 0 ..< 30 {
            try data.write(to: log, options: .atomic)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(notifications > 0)
        let afterReplacement = notifications
        for _ in 0 ..< 30 {
            try data.write(to: file)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(notifications > afterReplacement)
    }

    @MainActor
    @Test func reloadWaitsForItsOwnMemoryBudgetAndRetiresSupersededWork() async throws {
        let url = try makeOutlinedDocument(firstPageHeight: 420, secondPageHeight: 620)
        let replacement = try makeOutlinedDocument(firstPageHeight: 500, secondPageHeight: 680, thirdPageHeight: 560)
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: replacement)
        }
        let limit = 1024 * 1024
        let budget = PresentationMemoryBudget(maximumRetainedBytes: limit, maximumTransientBytes: limit)
        let policy = PDFPreparationMemoryPolicy(maximumSourceBytes: limit / 2, minimumWorkingBytes: limit)
        let source = try await PDFPreparedSource.load(url, memoryBudget: budget, memoryPolicy: policy)
        let presentation = try await PDFPresentationController.load(
            source, pageIndex: 0, liveReloadSettleDelay: .seconds(10)
        )
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()
        presentation.activate()
        let old = presentation.document
        try Data(contentsOf: replacement).write(to: url, options: .atomic)
        let reservation = try await budget.acquireReservation(cost: limit, priority: .visible)
        presentation.scheduleLiveReloadEvaluation()
        let previous = presentation.liveReloadTask
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await budget.snapshot().waitingReservations == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await budget.snapshot().waitingReservations == 1)
        #expect(presentation.document === old)
        presentation.scheduleLiveReloadEvaluation()
        await previous?.value
        #expect(presentation.document === old)
        await budget.releaseReservation(reservation)
        await presentation.liveReloadTask?.value
        #expect(presentation.document !== old)
        #expect(presentation.pageCount == 3)
        #expect(await budget.snapshot().reservedBytes == 0)
        #expect(await budget.snapshot().waitingReservations == 0)
    }

    @MainActor
    @Test func liveReloadSurvivesBrokenBuildAndAtomicallyPreservesSubpixelCameraAndSearch() async throws {
        let suite = "oneview-pdf-livereload-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PDFReadingPositionStore(defaults: defaults)

        let url = try makeOutlinedDocument(firstPageHeight: 420, secondPageHeight: 620)
        defer { try? FileManager.default.removeItem(at: url) }

        let source = try await PDFPreparedSource.load(url)
        let presentation = try await PDFPresentationController.load(
            source,
            pageIndex: 0,
            readingPositions: store,
            liveReloadSettleDelay: .milliseconds(25)
        )
        defer { presentation.invalidate() }

        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()
        presentation.activate()

        #expect(presentation.pageCount == 2)
        #expect(presentation.outline.count == 1)

        // Open search first, then scroll to a specific sub-pixel reading coordinate while search remains active.
        #expect(presentation.selectPage(at: 1))
        presentation.setScale(2.4)
        presentation.openSearch()
        presentation.search("Second")
        try await waitForPDFPreparation { !presentation.isSearching }
        #expect(presentation.searchResults.count == 1)

        let view = presentation.canvasView.pdfView
        let secondPage = try #require(presentation.document.page(at: 1))
        let anchorPointOnPage = CGPoint(x: 120, y: 360)
        let viewportTarget = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        presentation.positionDocument(point: anchorPointOnPage, on: secondPage, at: viewportTarget)

        // 1. Simulate a truncated/corrupted TeX compile mid-error: current valid PDF must stay untouched.
        try Data("%PDF-1.4\ntruncated broken TeX output without trailer".utf8).write(to: url)
        try await Task.sleep(for: .milliseconds(120))
        #expect(presentation.pageCount == 2)
        #expect(presentation.pageIndex == 1)
        #expect(abs(view.scaleFactor - 2.4) < 0.001)
        #expect(presentation.document.page(at: 1) != nil)

        // 2. Simulate latexmk / xelatex atomic replacement with a newly added 3rd page and updated outline.
        let replacementURL = try makeOutlinedDocument(
            firstPageHeight: 420,
            secondPageHeight: 620,
            thirdPageHeight: 500
        )
        let replacementBytes = try Data(contentsOf: replacementURL)
        try? FileManager.default.removeItem(at: replacementURL)
        try replacementBytes.write(to: url, options: .atomic)

        try await waitForPDFPreparation(timeout: .seconds(2)) {
            presentation.pageCount == 3
        }
        try await waitForPDFPreparation(timeout: .seconds(1)) {
            !presentation.isSearching && presentation.searchResults.count == 1
        }

        #expect(presentation.pageCount == 3)
        #expect(presentation.pageIndex == 1)
        #expect(abs(view.scaleFactor - 2.4) < 0.001)
        let reloadedSecondPage = try #require(presentation.document.page(at: 1))
        let projectedViewport = view.convert(anchorPointOnPage, from: reloadedSecondPage)
        let backing = max(view.window?.backingScaleFactor ?? 1, 1)
        #expect(abs(projectedViewport.x - viewportTarget.x) * backing <= 1.5)
        #expect(abs(projectedViewport.y - viewportTarget.y) * backing <= 1.5)

        let updatedFingerprint = FileContentFingerprint.make(for: url)
        #expect(store.position(for: url, fingerprint: updatedFingerprint)?.pageIndex == 1)
    }
}
