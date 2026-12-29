import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing

@MainActor
struct ViewerWindowRetirementTests {
    @Test func closingAWindowEndsItsPasswordChallengeAndReleasesTheViewer() async throws {
        let factory = PresentationCandidateFactory(buildOverride: { _, options in
            _ = try await options.requestPDFPassword?(false)
            throw CancellationError()
        })
        var viewer: ViewerModel? = ViewerModel(candidateFactory: factory)
        weak var held: ViewerModel?
        held = viewer
        var coordinator: ViewerWindowCoordinator? = try ViewerWindowCoordinator(
            viewer: #require(viewer), controls: ViewerControls(), presentationTraceChannel: nil
        )
        let prompt = try #require(viewer?.pdfPasswordPrompt)
        defer { prompt.cancel() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        viewer?.open(["A.pdf", "B.pdf"].map { directory.appendingPathComponent($0) })
        let start = ContinuousClock.now.advanced(by: .seconds(2))
        while prompt.fileName == nil, ContinuousClock.now < start {
            await Task.yield()
        }
        try #require(prompt.fileName == "A.pdf")

        coordinator?.handleWindowClosed()
        coordinator = nil
        viewer = nil
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while held != nil, ContinuousClock.now < deadline {
            await Task.yield()
        }
        #expect(prompt.fileName == nil)
        #expect(held == nil)
    }
}
