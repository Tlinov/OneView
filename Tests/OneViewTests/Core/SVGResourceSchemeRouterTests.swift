import Foundation
@testable import OneView
import Testing

@MainActor
struct SVGResourceSchemeRouterTests {
    @Test func loadRegistryCancellationRetiresEveryRegisteredLoad() throws {
        let registry = URLSchemeLoadRegistry()
        let first = try URLSchemeLoad(
            request: URLRequest(url: #require(URL(string: "https://oneview.invalid/first"))),
            consumer: SVGResourceConsumer()
        )
        let second = try URLSchemeLoad(
            request: URLRequest(url: #require(URL(string: "https://oneview.invalid/second"))),
            consumer: SVGResourceConsumer()
        )
        let firstTask = NSObject()
        let secondTask = NSObject()
        registry.register(first, for: ObjectIdentifier(firstTask))
        registry.register(second, for: ObjectIdentifier(secondTask))

        registry.cancelAll()

        #expect(first.isCancelled)
        #expect(second.isCancelled)
    }

    @Test func uniqueHostsRouteOnlyToTheirExactPreparedSource() async throws {
        let first = try fixture(marker: "first")
        let second = try fixture(marker: "second")
        defer {
            first.cleanUp()
            second.cleanUp()
        }
        let router = SVGResourceSchemeRouter()
        router.register(first.handler)
        router.register(second.handler)

        let firstConsumer = SVGResourceConsumer()
        let secondConsumer = SVGResourceConsumer()
        router.startLoad(
            request: URLRequest(url: first.handler.presentationURL),
            consumer: firstConsumer
        )
        router.startLoad(
            request: URLRequest(url: second.handler.presentationURL),
            consumer: secondConsumer
        )
        try await firstConsumer.waitUntilCompleted()
        try await secondConsumer.waitUntilCompleted()

        #expect(first.handler.presentationURL.host != second.handler.presentationURL.host)
        #expect(firstConsumer.data == first.source)
        #expect(secondConsumer.data == second.source)
    }

    @Test func retirementRejectsOnlyTheRetiredPresentation() async throws {
        let first = try fixture(marker: "first")
        let second = try fixture(marker: "second")
        defer {
            first.cleanUp()
            second.cleanUp()
        }
        let router = SVGResourceSchemeRouter()
        router.register(first.handler)
        router.register(second.handler)
        router.retire(first.handler)

        let retiredConsumer = SVGResourceConsumer()
        let liveConsumer = SVGResourceConsumer()
        router.startLoad(
            request: URLRequest(url: first.handler.presentationURL),
            consumer: retiredConsumer
        )
        router.startLoad(
            request: URLRequest(url: second.handler.presentationURL),
            consumer: liveConsumer
        )
        try await retiredConsumer.waitUntilCompleted()
        try await liveConsumer.waitUntilCompleted()

        #expect((retiredConsumer.error as? URLError)?.code == .badURL)
        #expect(liveConsumer.data == second.source)
    }

    private func fixture(marker: String) throws -> SVGRouterFixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-svg-router-\(UUID().uuidString)", isDirectory: true)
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
        return SVGRouterFixture(
            directory: directory,
            source: source,
            handler: SVGResourceSchemeHandler(source: prepared)
        )
    }
}

private struct SVGRouterFixture {
    let directory: URL
    let source: Data
    let handler: SVGResourceSchemeHandler

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}
