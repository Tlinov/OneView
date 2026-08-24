import AppKit
@testable import OneView
import Testing

@MainActor
struct TextDocumentWebEnvironmentTests {
    @Test func surfacesReuseOneProcessSeedWithoutSharingWebsiteData() {
        let memoryBudget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024,
            maximumTransientBytes: 1024
        )
        let environment = TextDocumentWebEnvironment(memoryBudget: memoryBudget)
        let firstCoordinator = coordinator(environment: environment)
        let secondCoordinator = coordinator(environment: environment)
        let seed = environment.configurationSeedIdentity
        let first = environment.makeWebView(frame: .zero, coordinator: firstCoordinator)
        let second = environment.makeWebView(frame: .zero, coordinator: secondCoordinator)

        #expect(environment.configurationSeedIdentity == seed)
        #expect(first.configuration.websiteDataStore !== second.configuration.websiteDataStore)
        #expect(environment.containsRoute(for: first))
        #expect(environment.containsRoute(for: second))

        environment.retire(first)
        #expect(!environment.containsRoute(for: first))
        #expect(environment.containsRoute(for: second))
        environment.retire(second)
    }

    @Test func memoryPressureReleasesTheDormantProcessSeed() async {
        let memoryBudget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024,
            maximumTransientBytes: 1024
        )
        let environment = TextDocumentWebEnvironment(memoryBudget: memoryBudget)
        await environment.prepareForUse()
        let seed = environment.configurationSeedIdentity

        await memoryBudget.handleMemoryPressure()

        #expect(environment.configurationGeneration == 1)
        #expect(environment.configurationSeedIdentity != seed)
    }

    private func coordinator(
        environment: TextDocumentWebEnvironment
    ) -> TextDocumentBridgeCoordinator {
        TextDocumentBridgeCoordinator(
            replaceSource: { _ in false },
            resourceSchemeHandler: environment.resourceSchemeHandler
        )
    }
}
