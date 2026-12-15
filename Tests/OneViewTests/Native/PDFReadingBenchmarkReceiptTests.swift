import Foundation
@testable import OneView
import Testing

struct PDFReadingBenchmarkReceiptTests {
    @Test func verifiesRawResponseTailAnchorAndCorpus() throws {
        try fixture().validate()
        #expect(throws: PDFReadingBenchmarkReceipt.Failure.invalidSamples) {
            try fixture(events: 199).validate()
        }
        #expect(throws: PDFReadingBenchmarkReceipt.Failure.anchor(1.001)) {
            try fixture(anchor: 1.001).validate()
        }
        #expect(throws: PDFReadingBenchmarkReceipt.Failure.response(p95: 5, p99: 20)) {
            try fixture(tail: 20).validate()
        }
        #expect(throws: PDFReadingBenchmarkReceipt.Failure.invalidCorpus) {
            try fixture(pages: [2, 20]).validate()
        }
    }

    private func fixture(
        events: Int = 200, tail: Double = 5, anchor: Double = 1, pages: [Int] = [2, 20, 50]
    ) throws -> PDFReadingBenchmarkReceipt {
        let response = Array(repeating: 5.0, count: events - 3) + [tail, tail, tail]
        return try PDFReadingBenchmarkReceipt(
            identity: .current(corpusHash: BenchmarkCorpusIdentity.hash(["pdf-reading"])),
            operatingSystem: "macOS",
            framesPerSecond: 120,
            corpusPageCounts: pages,
            corpusBytes: pages.map { $0 * 1024 },
            cold: .init(Array(repeating: 20, count: 20)),
            renderedResponse: .init(response),
            anchorErrorsPhysicalPixels: Array(repeating: anchor, count: 100)
        )
    }
}
