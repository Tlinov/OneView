import Foundation

enum NativePresentationFamily: String, CaseIterable, Codable {
    case pdf
    case svg
    case video
    case systemPreview
}

struct NativePresentationBenchmarkMetric: Codable, Equatable {
    let samplesMilliseconds: [Double]
    let p95Milliseconds: Double
    let maximumMilliseconds: Double

    init(_ samples: [Double]) {
        samplesMilliseconds = samples.map(Self.rounded)
        let sorted = samplesMilliseconds.sorted()
        let index = max(Int(ceil(Double(sorted.count) * 0.95)) - 1, 0)
        p95Milliseconds = sorted.isEmpty ? 0 : sorted[index]
        maximumMilliseconds = sorted.last ?? 0
    }

    private static func rounded(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }
}

struct NativePresentationBenchmarkBudgets: Codable, Equatable {
    let expectedSamplesPerFamily: Int
    let warmFirstFrameP95Milliseconds: Double
}

struct NativePresentationBenchmarkEnvironment: Codable, Equatable {
    let generatedAt: String
    let commit: String
    let hardwareModel: String
    let operatingSystem: String
}

struct NativePresentationBenchmarkReceipt: Codable, Equatable {
    let environment: NativePresentationBenchmarkEnvironment
    let warmFirstFrame: [String: NativePresentationBenchmarkMetric]
    let budgets: NativePresentationBenchmarkBudgets

    func validate() throws {
        for family in NativePresentationFamily.allCases {
            guard let metric = warmFirstFrame[family.rawValue] else {
                throw NativePresentationBenchmarkError.missingFamily(family)
            }
            guard metric.samplesMilliseconds.count == budgets.expectedSamplesPerFamily else {
                throw NativePresentationBenchmarkError.sampleCount(
                    family: family,
                    expected: budgets.expectedSamplesPerFamily,
                    actual: metric.samplesMilliseconds.count
                )
            }
            guard metric.p95Milliseconds <= budgets.warmFirstFrameP95Milliseconds else {
                throw NativePresentationBenchmarkError.firstFrame(
                    family: family,
                    milliseconds: metric.p95Milliseconds
                )
            }
        }
    }

    func write(to url: URL) throws {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

enum NativePresentationBenchmarkError: LocalizedError {
    case missingFamily(NativePresentationFamily)
    case sampleCount(family: NativePresentationFamily, expected: Int, actual: Int)
    case firstFrame(family: NativePresentationFamily, milliseconds: Double)
    case preparation(family: NativePresentationFamily, cause: String)

    var errorDescription: String? {
        switch self {
        case let .missingFamily(family):
            "Missing warm first-frame samples for \(family.rawValue)."
        case let .sampleCount(family, expected, actual):
            "\(family.rawValue) has \(actual) samples; expected \(expected)."
        case let .firstFrame(family, milliseconds):
            "\(family.rawValue) warm first-frame p95 is \(milliseconds) ms."
        case let .preparation(family, cause):
            "\(family.rawValue) native presentation failed: \(cause)"
        }
    }
}
