import CoreGraphics
import Foundation
@testable import OneView
import Testing

struct PDFSourcePreparationTests {
    @Test func sourceLimitAndParseWorkingSetAreExplicit() throws {
        let policy = PDFPreparationMemoryPolicy(
            maximumSourceBytes: 100,
            minimumWorkingBytes: 16,
            workingSetMultiplier: 3
        )

        #expect(try policy.plan(fileBytes: 4) == .init(
            fileBytes: 4,
            estimatedWorkingBytes: 16
        ))
        #expect(try policy.plan(fileBytes: 20) == .init(
            fileBytes: 20,
            estimatedWorkingBytes: 60
        ))
        #expect(throws: PresentationPreparationError.resourceLimitExceeded(
            actualBytes: 101,
            maximumBytes: 100
        )) {
            _ = try policy.plan(fileBytes: 101)
        }
    }

    @Test func warmMetadataKeepsNoPDFDocumentAndReleasesParseReservation() async throws {
        let url = try makePDF()
        defer { try? FileManager.default.removeItem(at: url) }
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024,
            maximumTransientBytes: 1024 * 1024
        )
        let policy = PDFPreparationMemoryPolicy(
            maximumSourceBytes: 1024 * 1024,
            minimumWorkingBytes: 1024,
            workingSetMultiplier: 2
        )

        let metadata = try await PDFWarmMetadata.load(
            url,
            memoryBudget: budget,
            memoryPolicy: policy
        )

        #expect(metadata.pageCount == 2)
        #expect(metadata.firstPageGeometry == .points(CGSize(width: 400, height: 300)))
        #expect(metadata.sourceFingerprint == FileContentFingerprint.make(for: url))
        #expect(await budget.snapshot().reservedBytes == 0)
    }

    @Test func preparedSourceCarriesIdentityWithoutRetainingAPDFKitDocument() async throws {
        let url = try makePDF()
        defer { try? FileManager.default.removeItem(at: url) }
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024,
            maximumTransientBytes: 1024 * 1024
        )
        let policy = PDFPreparationMemoryPolicy(
            maximumSourceBytes: 1024 * 1024,
            minimumWorkingBytes: 1024,
            workingSetMultiplier: 2
        )

        let source = try await PDFPreparedSource.load(
            url,
            memoryBudget: budget,
            memoryPolicy: policy
        )

        #expect(source.pageCount == 2)
        #expect(source.firstPageGeometry == .points(CGSize(width: 400, height: 300)))
        #expect(source.sourceFingerprint == FileContentFingerprint.make(for: url))
        #expect(source.parseWorkingBytes >= 1024)
        #expect(await budget.snapshot().reservedBytes == 0)
    }

    private func makePDF() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-pdf-source-\(UUID().uuidString).pdf")
        let consumer = try #require(CGDataConsumer(url: url as CFURL))
        var mediaBox = CGRect(x: 0, y: 0, width: 400, height: 300)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        for _ in 0 ..< 2 {
            context.beginPDFPage(nil)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }
}
