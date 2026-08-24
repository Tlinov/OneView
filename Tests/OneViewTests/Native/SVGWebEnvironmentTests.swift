import AppKit
@testable import OneView
import Testing

@MainActor
struct SVGWebEnvironmentTests {
    @Test func presentationsReuseOneProcessSeedWithoutSharingWebsiteState() throws {
        let memoryBudget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024,
            maximumTransientBytes: 1024
        )
        let environment = SVGWebEnvironment(memoryBudget: memoryBudget)
        let first = try fixture(marker: "first")
        let second = try fixture(marker: "second")
        defer {
            environment.retire(first.handler)
            environment.retire(second.handler)
            first.cleanUp()
            second.cleanUp()
        }
        let seed = try #require(environment.processSeedIdentity)
        let firstView = environment.makeWebView(
            frame: .zero,
            resourceHandler: first.handler,
            scriptPolicy: .isolated
        )
        let secondView = environment.makeWebView(
            frame: .zero,
            resourceHandler: second.handler,
            scriptPolicy: .disabled
        )

        #expect(environment.processSeedIdentity == seed)
        #expect(firstView.configuration.websiteDataStore !== secondView.configuration.websiteDataStore)
        #expect(firstView.configuration.userContentController !== secondView.configuration.userContentController)
        #expect(firstView.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        #expect(!secondView.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        #expect(environment.containsRoute(for: first.handler))
        #expect(environment.containsRoute(for: second.handler))

        environment.retire(first.handler)
        #expect(!environment.containsRoute(for: first.handler))
        #expect(environment.containsRoute(for: second.handler))
    }

    @Test func memoryPressureReleasesTheDormantProcessSeedUntilTheNextUse() async throws {
        let memoryBudget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024,
            maximumTransientBytes: 1024
        )
        let environment = SVGWebEnvironment(memoryBudget: memoryBudget)
        await environment.prepareForUse()
        #expect(environment.processSeedIdentity != nil)

        await memoryBudget.handleMemoryPressure()

        #expect(environment.configurationGeneration == 1)
        #expect(environment.processSeedIdentity == nil)

        let fixture = try fixture(marker: "replacement")
        defer {
            environment.retire(fixture.handler)
            fixture.cleanUp()
        }
        _ = environment.makeWebView(
            frame: .zero,
            resourceHandler: fixture.handler,
            scriptPolicy: .isolated
        )
        #expect(environment.processSeedIdentity != nil)
        #expect(environment.configurationGeneration == 1)
    }

    private func fixture(marker: String) throws -> SVGEnvironmentFixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-svg-environment-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let documentURL = directory.appendingPathComponent("document.svg")
        let source = Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="120" height="80">
              <rect id="\(marker)" width="120" height="80"/>
            </svg>
            """.utf8
        )
        try source.write(to: documentURL)
        let prepared = try SVGPreparedSourceLoader.loadSynchronously(documentURL)
        return SVGEnvironmentFixture(
            directory: directory,
            handler: SVGResourceSchemeHandler(source: prepared)
        )
    }
}

private struct SVGEnvironmentFixture {
    let directory: URL
    let handler: SVGResourceSchemeHandler

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}
