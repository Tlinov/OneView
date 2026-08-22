import Foundation
@testable import OneView
import Testing

struct OneViewPreviewResourceBudgetTests {
    @MainActor
    @Test func memoryPressureDropsThePassiveRenderedFrame() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-budgeted-preview-\(UUID().uuidString).md")
        try Data("# Budgeted preview".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let budget = PresentationResourceBudget(maximumBytes: 32 * 1024 * 1024)
        let service = OneViewPreviewService(
            pipeline: RasterPipeline(
                resourceBudget: budget,
                cacheRetention: .passive
            ),
            resourceBudget: budget
        )

        let first = try await service.preview(for: url, maximumPixelDimension: 320)
        let cached = try await service.preview(for: url, maximumPixelDimension: 320)
        #expect(first.image === cached.image)
        #expect(await budget.snapshot().passiveArtifacts == 1)

        await budget.handleMemoryPressure()
        #expect(await budget.snapshot().passiveArtifacts == 0)
        let renderedAgain = try await service.preview(for: url, maximumPixelDimension: 320)

        #expect(first.image !== renderedAgain.image)
    }
}
