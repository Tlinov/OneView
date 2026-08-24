import CoreGraphics
import Foundation
@testable import OneView
import Testing

struct SystemPreviewSourcePreparationTests {
    @Test func loaderTransfersOneExactWarmFrameAndReleasesItsReservation() async throws {
        let fixture = try SystemPreviewSourceFixture()
        defer { fixture.remove() }
        let artifact = try fixture.artifact()
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024 * 1024,
            maximumTransientBytes: 8 * 1024 * 1024
        )
        let loader = SystemPreviewSourceLoader(renderer: SystemPreviewRendererStub { _ in
            artifact
        })

        let source = try await loader.load(
            fixture.url,
            priority: .userInitiated,
            memoryBudget: budget
        )

        #expect(source.warmFrame?.image === artifact.image)
        #expect(source.sourceGeometry == artifact.sourceGeometry)
        #expect(source.sourceFingerprint == FileContentFingerprint.make(for: fixture.url))
        #expect(await budget.snapshot().reservedBytes == 0)
    }

    @Test func thumbnailFailureKeepsTheBoundedLiveQuickLookFallback() async throws {
        let fixture = try SystemPreviewSourceFixture()
        defer { fixture.remove() }
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024 * 1024,
            maximumTransientBytes: 8 * 1024 * 1024
        )
        let loader = SystemPreviewSourceLoader(renderer: SystemPreviewRendererStub { _ in
            throw PresentationPreparationError.timedOut
        })

        let source = try await loader.load(
            fixture.url,
            priority: .userInitiated,
            memoryBudget: budget
        )

        #expect(source.warmFrame == nil)
        #expect(source.sourceGeometry == PresentationSourceRepository.SystemPreviewSource.defaultGeometry)
        #expect(source.sourceFingerprint == FileContentFingerprint.make(for: fixture.url))
        #expect(await budget.snapshot().reservedBytes == 0)
    }

    @Test func sourceMutationDuringWarmFrameGenerationCannotPublishMixedIdentity() async throws {
        let fixture = try SystemPreviewSourceFixture()
        defer { fixture.remove() }
        let artifact = try fixture.artifact()
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024 * 1024,
            maximumTransientBytes: 8 * 1024 * 1024
        )
        let loader = SystemPreviewSourceLoader(renderer: SystemPreviewRendererStub { _ in
            try Data("replacement".utf8).write(to: fixture.url, options: .atomic)
            return artifact
        })

        await #expect(throws: PresentationPreparationError.sourceChangedDuringPreparation) {
            try await loader.load(
                fixture.url,
                priority: .userInitiated,
                memoryBudget: budget
            )
        }
        #expect(await budget.snapshot().reservedBytes == 0)
    }
}

private struct SystemPreviewRendererStub: PassivePreviewRendering {
    let operation: @Sendable (PassivePreviewRequest) async throws -> PassivePreviewArtifact

    func render(_ request: PassivePreviewRequest) async throws -> PassivePreviewArtifact {
        try await operation(request)
    }
}

private struct SystemPreviewSourceFixture {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-system-source-\(UUID().uuidString).rtf")
        try Data("{\\rtf1 exact source}".utf8).write(to: url)
    }

    func artifact() throws -> PassivePreviewArtifact {
        let context = try #require(CGContext(
            data: nil,
            width: 8,
            height: 5,
            bitsPerComponent: 8,
            bytesPerRow: 32,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(context.makeImage())
        return PassivePreviewArtifact(
            image: image,
            sourceGeometry: .inferredPoints(CGSize(width: 8, height: 5)),
            formatName: "RTF",
            itemIndex: 0,
            itemCount: 1
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}
