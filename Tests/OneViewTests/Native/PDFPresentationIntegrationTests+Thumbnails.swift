import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

extension PDFPresentationIntegrationTests {
    @MainActor
    @Test func lastThumbnailWaiterCancelsTheQueuedLoadAndSharedImagesRespectPressure() async throws {
        let url = try makeOutlinedDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let limit = 128 * 1024 * 1024
        let budget = PresentationMemoryBudget(maximumRetainedBytes: limit, maximumTransientBytes: limit)
        let source = try await PDFPreparedSource.load(url, memoryBudget: budget)
        let reader = try await PDFPresentationController.load(source, pageIndex: 0)
        defer { reader.invalidate() }

        let blocker = try await budget.acquireReservation(cost: limit, priority: .visible)
        let abandoned = Task { await reader.asyncThumbnail(at: 0) != nil }
        try await waitForThumbnailReservations(1, budget: budget)
        abandoned.cancel()
        #expect(await !abandoned.value)
        try await waitForThumbnailReservations(0, budget: budget)
        #expect(reader.cachedThumbnail(at: 0) == nil)

        let first = Task { await reader.asyncThumbnail(at: 0) != nil }
        try await waitForThumbnailReservations(1, budget: budget)
        var joined = false
        let second = Task {
            joined = true
            return await reader.asyncThumbnail(at: 0) != nil
        }
        try await waitForPDFPreparation { joined }
        first.cancel()
        await budget.releaseReservation(blocker)
        #expect(await !first.value)
        #expect(await second.value)
        let image = try #require(reader.cachedThumbnail(at: 0))
        #expect(await budget.snapshot().retainedBytes == image.bytesPerRow * image.height)
        await budget.handleMemoryPressure()
        #expect(reader.cachedThumbnail(at: 0) == nil)
        #expect(await budget.snapshot().retainedBytes == 0)
    }

    private func waitForThumbnailReservations(_ count: Int, budget: PresentationMemoryBudget) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await budget.snapshot().waitingReservations != count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await budget.snapshot().waitingReservations == count)
    }

    @MainActor
    @Test func thumbnailUpgradesToRetinaAndTracksPageRotation() async throws {
        let url = try makeOutlinedDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()

        let small = try #require(await presentation.asyncThumbnail(at: 0, maxPixelSize: 110))
        let large = try #require(await presentation.asyncThumbnail(at: 0, maxPixelSize: 440))
        #expect(large.width > small.width)
        #expect(large.width > large.height)
        let reused = await presentation.asyncThumbnail(at: 0, maxPixelSize: 220)
        #expect(reused === large)
        let original = DocumentPageRailSource.pdf(presentation).previewIdentity
        presentation.rotateRight()
        #expect(DocumentPageRailSource.pdf(presentation).previewIdentity != original)
        let rotated = try #require(await presentation.asyncThumbnail(at: 0, maxPixelSize: 440))
        #expect(rotated.width < rotated.height)
    }

    @MainActor
    @Test func thumbnailWaitsForCommittedReplacementEvenWithSamePageCount() async throws {
        let url = try makeOutlinedDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let replacement = try makeOutlinedDocument(firstPageHeight: 780)
        defer { try? FileManager.default.removeItem(at: replacement) }
        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()

        let first = try #require(await presentation.asyncThumbnail(at: 0))
        let original = DocumentPageRailSource.pdf(presentation).previewIdentity
        try Data(contentsOf: replacement).write(to: url, options: .atomic)
        #expect(await presentation.asyncThumbnail(at: 1) == nil)
        #expect(presentation.cachedThumbnail(at: 0) === first)
        presentation.activate()
        presentation.scheduleLiveReloadEvaluation()
        await presentation.liveReloadTask?.value
        #expect(presentation.pageCount == 2)
        #expect(DocumentPageRailSource.pdf(presentation).previewIdentity != original)
        let updated = try #require(await presentation.asyncThumbnail(at: 0))
        #expect(updated.height > updated.width)
    }

    @MainActor
    @Test func thumbnailCannotBypassTheReadersMemoryLimit() async throws {
        let url = try makeOutlinedDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let limit = 1024 * 1024
        let budget = PresentationMemoryBudget(maximumRetainedBytes: limit, maximumTransientBytes: limit)
        let policy = PDFPreparationMemoryPolicy(maximumSourceBytes: limit / 2, minimumWorkingBytes: limit)
        let source = try await PDFPreparedSource.load(url, memoryBudget: budget, memoryPolicy: policy)
        let presentation = try await PDFPresentationController.load(source, pageIndex: 0)
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()
        presentation.activate()

        #expect(presentation.thumbnails == nil)
        #expect(await presentation.asyncThumbnail(at: 0, maxPixelSize: 1024) == nil)
        #expect(presentation.cachedThumbnail(at: 0) == nil)
        #expect(await presentation.asyncThumbnail(at: 0, maxPixelSize: 220) != nil)
        #expect(await budget.snapshot().reservedBytes == 0)
        presentation.invalidate()
        #expect(presentation.cachedThumbnail(at: 0) == nil)
        #expect(await presentation.asyncThumbnail(at: 0) == nil)
    }
}
