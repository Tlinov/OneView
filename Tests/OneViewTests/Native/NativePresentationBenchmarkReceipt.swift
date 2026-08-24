import Foundation
@testable import OneView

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

    func validate() throws {
        let rebuilt = Self(samplesMilliseconds)
        guard !samplesMilliseconds.isEmpty,
              samplesMilliseconds.allSatisfy({ $0.isFinite && $0 >= 0 }),
              rebuilt.p95Milliseconds == p95Milliseconds,
              rebuilt.maximumMilliseconds == maximumMilliseconds
        else {
            throw NativePresentationBenchmarkError.invalidMetric
        }
    }
}

struct NativePresentationBenchmarkEnvironment: Codable, Equatable {
    let generatedAt: String
    let hardwareModel: String
    let operatingSystem: String
}

struct NativeBenchmarkFamilyReceipt: Codable, Equatable {
    let identity: ReleasePerformanceReceiptIdentity
    let environment: NativePresentationBenchmarkEnvironment
    let family: NativePresentationFamily
    let metric: NativePresentationBenchmarkMetric
    let budgets: NativePresentationReleaseBudget

    func validate() throws {
        try identity.validate()
        guard budgets == ReleasePerformanceBudgets.shared.manifest.nativePresentation else {
            throw NativePresentationBenchmarkError.budgetMismatch
        }
        try metric.validate()
        guard metric.samplesMilliseconds.count == budgets.samplesPerFamily else {
            throw NativePresentationBenchmarkError.sampleCount(
                family: family,
                expected: budgets.samplesPerFamily,
                actual: metric.samplesMilliseconds.count
            )
        }
    }

    func write(to url: URL) throws {
        try validate()
        try NativePresentationBenchmarkReceipt.write(self, to: url)
    }

    static func read(from url: URL) throws -> Self {
        let receipt = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        try receipt.validate()
        return receipt
    }
}

struct NativePresentationBenchmarkReceipt: Codable, Equatable {
    let identity: ReleasePerformanceReceiptIdentity
    let environment: NativePresentationBenchmarkEnvironment
    let warmFirstFrame: [String: NativePresentationBenchmarkMetric]
    let budgets: NativePresentationReleaseBudget

    func validate() throws {
        try identity.validate()
        guard budgets == ReleasePerformanceBudgets.shared.manifest.nativePresentation else {
            throw NativePresentationBenchmarkError.budgetMismatch
        }
        let expectedFamilies = Set(NativePresentationFamily.allCases.map(\.rawValue))
        guard Set(warmFirstFrame.keys) == expectedFamilies else {
            throw NativePresentationBenchmarkError.unexpectedFamilies
        }
        for family in NativePresentationFamily.allCases {
            guard let metric = warmFirstFrame[family.rawValue] else {
                throw NativePresentationBenchmarkError.missingFamily(family)
            }
            try metric.validate()
            guard metric.samplesMilliseconds.count == budgets.samplesPerFamily else {
                throw NativePresentationBenchmarkError.sampleCount(
                    family: family,
                    expected: budgets.samplesPerFamily,
                    actual: metric.samplesMilliseconds.count
                )
            }
            guard metric.p95Milliseconds <= budgets.warmExactFrameP95Milliseconds else {
                throw NativePresentationBenchmarkError.firstFrame(
                    family: family,
                    milliseconds: metric.p95Milliseconds
                )
            }
        }
    }

    func write(to url: URL) throws {
        try validate()
        try Self.write(self, to: url)
    }

    static func aggregate(
        _ partials: [NativeBenchmarkFamilyReceipt],
        generatedAt: String
    ) throws -> Self {
        guard let first = partials.first else {
            throw NativePresentationBenchmarkError.unexpectedFamilies
        }
        try partials.forEach { try $0.validate() }
        guard partials.allSatisfy({ $0.identity == first.identity }) else {
            throw NativePresentationBenchmarkError.partialIdentityMismatch
        }
        guard partials.allSatisfy({
            $0.environment.hardwareModel == first.environment.hardwareModel
                && $0.environment.operatingSystem == first.environment.operatingSystem
        }) else {
            throw NativePresentationBenchmarkError.partialEnvironmentMismatch
        }
        let familyNames = partials.map(\.family.rawValue)
        guard Set(familyNames).count == partials.count else {
            throw NativePresentationBenchmarkError.duplicateFamily
        }
        let measurements = Dictionary(
            uniqueKeysWithValues: partials.map { ($0.family.rawValue, $0.metric) }
        )
        let receipt = Self(
            identity: first.identity,
            environment: NativePresentationBenchmarkEnvironment(
                generatedAt: generatedAt,
                hardwareModel: first.environment.hardwareModel,
                operatingSystem: first.environment.operatingSystem
            ),
            warmFirstFrame: measurements,
            budgets: first.budgets
        )
        try receipt.validate()
        return receipt
    }

    fileprivate static func write(_ value: some Encodable, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try encoder.encode(value).write(to: url, options: .atomic)
    }
}

enum NativePresentationBenchmarkError: LocalizedError, Equatable {
    case budgetMismatch
    case unexpectedFamilies
    case invalidMetric
    case missingFamily(NativePresentationFamily)
    case sampleCount(family: NativePresentationFamily, expected: Int, actual: Int)
    case firstFrame(family: NativePresentationFamily, milliseconds: Double)
    case preparation(family: NativePresentationFamily, cause: String)
    case partialIdentityMismatch
    case partialEnvironmentMismatch
    case duplicateFamily

    var errorDescription: String? {
        switch self {
        case .budgetMismatch:
            "Native presentation receipt uses another release budget."
        case .unexpectedFamilies:
            "Native presentation receipt has an incomplete or unknown family set."
        case .invalidMetric:
            "Native presentation receipt contains invalid or inconsistent samples."
        case let .missingFamily(family):
            "Missing warm first-frame samples for \(family.rawValue)."
        case let .sampleCount(family, expected, actual):
            "\(family.rawValue) has \(actual) samples; expected \(expected)."
        case let .firstFrame(family, milliseconds):
            "\(family.rawValue) warm first-frame p95 is \(milliseconds) ms."
        case let .preparation(family, cause):
            "\(family.rawValue) native presentation failed: \(cause)"
        case .partialIdentityMismatch:
            "Native presentation partial receipts describe different source evidence."
        case .partialEnvironmentMismatch:
            "Native presentation partial receipts were produced on different hosts."
        case .duplicateFamily:
            "Native presentation partial receipts contain a duplicate family."
        }
    }
}
