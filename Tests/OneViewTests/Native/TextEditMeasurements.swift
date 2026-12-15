import Foundation
@testable import OneView

struct TextEditMeasurements: Codable {
    let first: TextDocumentBenchmarkMetric
    let start: TextDocumentBenchmarkMetric
    let middle: TextDocumentBenchmarkMetric
    let end: TextDocumentBenchmarkMetric

    private static var sampleCount: Int {
        ReleasePerformanceBudgets.shared.manifest.interaction.minimumEvents
    }

    func validate(limit: Double) throws {
        try first.validate(expectedCount: Self.firstSampleCount)
        for metric in [start, middle, end] {
            try metric.validate(expectedCount: Self.sampleCount)
        }
        for metric in [first, start, middle, end] {
            guard metric.p95Milliseconds <= limit else {
                throw TextDocumentBenchmarkValidationError.eightMiBEdit(metric.p95Milliseconds)
            }
        }
    }

    private static var firstSampleCount: Int {
        ReleasePerformanceBudgets.shared.manifest.nativePresentation.samplesPerFamily
    }

    @MainActor
    static func measure(_ source: String) async throws -> Self {
        guard source.utf8.count >= 8 * 1024 * 1024 else { throw TextDocumentBenchmarkValidationError.invalidEvidence }
        let length = source.utf16.count
        var first: [Double] = []
        for _ in 0 ..< firstSampleCount {
            let samples = try await measure(source, at: length, count: 1)
            first.append(contentsOf: samples.samplesMilliseconds)
        }
        return try await Self(
            first: .init(first),
            start: measure(source, at: 0, count: sampleCount),
            middle: measure(source, at: length / 2, count: sampleCount),
            end: measure(source, at: length, count: sampleCount)
        )
    }

    @MainActor
    private static func measure(
        _ source: String,
        at offset: Int,
        count: Int
    ) async throws -> TextDocumentBenchmarkMetric {
        let document = EditableTextDocument(
            url: URL(fileURLWithPath: "/tmp/oneview-benchmark.txt"),
            format: .source(.plain),
            source: source
        )
        await document.prepareForEditing()
        var samples: [Double] = []
        samples.reserveCapacity(count)
        for index in 0 ..< count {
            let position = offset + index
            let changes: [[String: Any]] = [["from": position, "to": position, "insert": "x"]]
            let started = DispatchTime.now().uptimeNanoseconds
            guard let edits = TextDocumentEdit.decode(changes), document.apply(edits, composing: false) else {
                throw DiagramBenchmarkError.inputDidNotCommit
            }
            let elapsed = DispatchTime.now().uptimeNanoseconds - started
            guard document.sourceRevision == index + 1 else { throw DiagramBenchmarkError.inputDidNotCommit }
            samples.append(Double(elapsed) / 1_000_000)
        }
        var expected = source
        let insertion = String.Index(utf16Offset: offset, in: source)
        expected.insert(contentsOf: String(repeating: "x", count: count), at: insertion)
        guard document.source.utf8.elementsEqual(expected.utf8) else { throw DiagramBenchmarkError.inputDidNotCommit }
        return TextDocumentBenchmarkMetric(samples)
    }
}
