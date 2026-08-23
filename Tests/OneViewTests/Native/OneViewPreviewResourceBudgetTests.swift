import CoreGraphics
import Foundation
@testable import OneView
import Testing

struct OneViewPreviewFlightAndAdmissionTests {
    @Test func identicalWaitersSharePreparationAndOneCancellationKeepsItAlive() async throws {
        let fixture = try PreviewTestFixture(plan: .systemPreview)
        defer { fixture.remove() }
        let renderer = ControlledPassivePreviewRenderer()
        let budget = makePreviewBudget()
        let service = makePreviewService(
            budget: budget,
            plan: .systemPreview,
            renderer: renderer
        )

        let first = Task {
            try await service.preview(for: fixture.url, maximumPixelDimension: 128)
        }
        try await waitForPreviewCondition { await renderer.startCount == 1 }
        let second = Task {
            try await service.preview(for: fixture.url, maximumPixelDimension: 128)
        }
        try await Task.sleep(for: .milliseconds(20))

        first.cancel()
        await #expect(throws: CancellationError.self) {
            try await first.value
        }
        #expect(await renderer.startCount == 1)
        #expect(await renderer.cancellationCount == 0)
        await renderer.releaseAll()

        let rendered = try await second.value
        let cached = try await service.preview(for: fixture.url, maximumPixelDimension: 128)
        let snapshot = await budget.snapshot()

        #expect(rendered.image === cached.image)
        #expect(await renderer.startCount == 1)
        #expect(snapshot.reservations == 0)
        #expect(snapshot.retainedBytes == rendered.image.byteCount)
        #expect(snapshot.passiveArtifacts == 1)
    }

    @Test func cancellingEveryWaiterStopsSharedPreparationAndReleasesReservation() async throws {
        let fixture = try PreviewTestFixture(plan: .systemPreview)
        defer { fixture.remove() }
        let renderer = ControlledPassivePreviewRenderer()
        let budget = makePreviewBudget()
        let service = makePreviewService(
            budget: budget,
            plan: .systemPreview,
            renderer: renderer
        )

        let first = Task {
            try await service.preview(for: fixture.url, maximumPixelDimension: 128)
        }
        try await waitForPreviewCondition { await renderer.startCount == 1 }
        let second = Task {
            try await service.preview(for: fixture.url, maximumPixelDimension: 128)
        }
        try await Task.sleep(for: .milliseconds(20))

        first.cancel()
        second.cancel()

        await #expect(throws: CancellationError.self) { try await first.value }
        await #expect(throws: CancellationError.self) { try await second.value }
        try await waitForPreviewCondition {
            let snapshot = await budget.snapshot()
            return await renderer.cancellationCount == 1
                && snapshot.reservations == 0
        }

        let snapshot = await budget.snapshot()
        #expect(snapshot.reservedBytes == 0)
        #expect(snapshot.artifacts == 0)

        await renderer.releaseAll()
        _ = try await service.preview(for: fixture.url, maximumPixelDimension: 128)
        #expect(await renderer.startCount == 2)
    }

    @Test func memoryPressureCancelsPassivePreparationButPreservesVisiblePreparation() async throws {
        let passiveFixture = try PreviewTestFixture(plan: .systemPreview)
        let visibleFixture = try PreviewTestFixture(plan: .systemPreview)
        defer {
            passiveFixture.remove()
            visibleFixture.remove()
        }
        let passiveRenderer = ControlledPassivePreviewRenderer()
        let visibleRenderer = ControlledPassivePreviewRenderer()
        let passiveBudget = makePreviewBudget()
        let visibleBudget = makePreviewBudget()
        let passiveService = makePreviewService(
            budget: passiveBudget,
            plan: .systemPreview,
            renderer: passiveRenderer
        )
        let visibleService = makePreviewService(
            budget: visibleBudget,
            plan: .systemPreview,
            renderer: visibleRenderer
        )

        let passive = Task.detached(priority: .background) {
            try await passiveService.preview(
                for: passiveFixture.url,
                maximumPixelDimension: 128
            )
        }
        let visible = Task.detached(priority: .userInitiated) {
            try await visibleService.preview(
                for: visibleFixture.url,
                maximumPixelDimension: 128
            )
        }
        try await waitForPreviewCondition {
            let passiveStarts = await passiveRenderer.startCount
            let visibleStarts = await visibleRenderer.startCount
            return passiveStarts == 1 && visibleStarts == 1
        }

        await passiveBudget.handleMemoryPressure()
        await visibleBudget.handleMemoryPressure()

        await #expect(throws: CancellationError.self) { try await passive.value }
        try await waitForPreviewCondition { await passiveBudget.snapshot().reservations == 0 }
        #expect(await passiveRenderer.cancellationCount == 1)
        #expect(await visibleRenderer.cancellationCount == 0)
        #expect(await visibleBudget.snapshot().reservations == 1)

        await visibleRenderer.releaseAll()
        _ = try await visible.value
        #expect(await visibleBudget.snapshot().reservations == 0)
    }

    @Test func everyNonRasterFamilyAcquiresTheTransientBudgetBeforeRendering() async throws {
        let plans: [PresentationPlan] = [
            .svg,
            .video,
            .text(.markdown),
            .systemPreview,
        ]

        for plan in plans {
            let fixture = try PreviewTestFixture(plan: plan)
            let renderer = CountingPassivePreviewRenderer()
            let budget = PresentationMemoryBudget(
                maximumRetainedBytes: 1024 * 1024,
                maximumTransientBytes: 1
            )
            let service = makePreviewService(
                budget: budget,
                plan: plan,
                renderer: renderer
            )
            defer { fixture.remove() }

            do {
                _ = try await service.preview(
                    for: fixture.url,
                    maximumPixelDimension: 64
                )
                Issue.record("Expected transient admission to reject \(plan)")
            } catch let error as PresentationMemoryError {
                guard case let .transientLimitExceeded(requestedBytes, maximumBytes) = error else {
                    Issue.record("Unexpected memory error for \(plan): \(error)")
                    continue
                }
                let minimumRequest = if case .text = plan { 1 } else { 64 * 64 * 4 }
                #expect(requestedBytes >= minimumRequest)
                #expect(maximumBytes == 1)
            } catch {
                Issue.record("Unexpected error for \(plan): \(error)")
            }

            #expect(await renderer.startCount == 0)
            #expect(await budget.snapshot().reservations == 0)
        }
    }

    @Test func renderingFailureLeavesNoFlightReservationOrArtifact() async throws {
        let fixture = try PreviewTestFixture(plan: .systemPreview)
        defer { fixture.remove() }
        let renderer = FailingPassivePreviewRenderer()
        let budget = makePreviewBudget()
        let service = makePreviewService(
            budget: budget,
            plan: .systemPreview,
            renderer: renderer
        )

        for _ in 0 ..< 2 {
            await #expect(throws: PreviewTestError.renderingFailed) {
                try await service.preview(for: fixture.url, maximumPixelDimension: 128)
            }
            let snapshot = await budget.snapshot()
            #expect(snapshot.reservations == 0)
            #expect(snapshot.artifacts == 0)
        }

        #expect(await renderer.startCount == 2)
    }
}
