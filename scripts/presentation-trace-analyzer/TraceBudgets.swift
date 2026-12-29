import CryptoKit
import Darwin
import Foundation

struct IdleCPUProcessReceipt: Codable {
    let rootProcessID: Int32
    let bundleIdentifier: String
    let baselineEngineProcessIDs: [Int32]
    let sampleIntervalMilliseconds: UInt32
    let processScope: String
    let samplesCorePercent: [Double]
    let rootCorePercent: [Double]
    let candidateEngineCorePercent: [Double]
    let candidateEngineProcessIDs: [[Int32]]
}

struct PresentationTraceIdentity: Codable, Equatable {
    let budgetSchemaVersion: Int
    let budgetHash: String
    let corpusHash: String
    let commit: String

    func validate(budget: TraceBudgetSnapshot, currentCommit: String) throws {
        guard budgetSchemaVersion == budget.manifest.schemaVersion,
              budgetHash == budget.contentHash
        else { throw TraceAnalysisError.budgetIdentity }
        guard Self.isSHA256(corpusHash) else { throw TraceAnalysisError.corpusIdentity }
        guard Self.isRevision(commit), Self.isRevision(currentCommit) else {
            throw TraceAnalysisError.commitIdentity
        }
        guard commit.lowercased() == currentCommit.lowercased() else {
            throw TraceAnalysisError.commitMismatch(expected: currentCommit, actual: commit)
        }
    }

    static func isRevision(_ value: String) -> Bool {
        (value.count == 40 || value.count == 64) && value.allSatisfy(\.isHexDigit)
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy(\.isHexDigit)
    }
}

struct TraceMainThreadBudget: Codable, Equatable {
    let presentationCommitMaximumMilliseconds: Double
}

struct TraceProfileBudget: Codable, Equatable {
    let maximumAnimationHitches: Int
    let maximumPotentialHangs: Int
    let peakResidentIncreaseBytes: UInt64
    let finalResidentIncreaseBytes: UInt64
    let allowsMonotonicResidentGrowth: Bool
}

struct TraceIdleBudget: Codable, Equatable {
    let pausedSVGMaximumCorePercent: Double
    let pausedVideoMaximumCorePercent: Double
}

struct TraceBudgetManifest: Codable, Equatable {
    let schemaVersion: Int
    let mainThread: TraceMainThreadBudget
    let profile: TraceProfileBudget
    let idle: TraceIdleBudget
}

struct TraceBudgetSnapshot {
    let manifest: TraceBudgetManifest
    let contentHash: String
}

enum TraceBudgetCatalog {
    static let currentSchemaVersion = 1

    static func load(from url: URL) throws -> TraceBudgetSnapshot {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let manifest = try JSONDecoder().decode(TraceBudgetManifest.self, from: data)
        guard manifest.schemaVersion == currentSchemaVersion,
              manifest.mainThread.presentationCommitMaximumMilliseconds.isFinite,
              manifest.mainThread.presentationCommitMaximumMilliseconds > 0,
              manifest.profile.maximumAnimationHitches >= 0,
              manifest.profile.maximumPotentialHangs >= 0,
              manifest.profile.peakResidentIncreaseBytes > 0,
              manifest.profile.finalResidentIncreaseBytes > 0,
              manifest.profile.finalResidentIncreaseBytes
              <= manifest.profile.peakResidentIncreaseBytes,
              manifest.idle.pausedSVGMaximumCorePercent.isFinite,
              manifest.idle.pausedSVGMaximumCorePercent > 0,
              manifest.idle.pausedVideoMaximumCorePercent.isFinite,
              manifest.idle.pausedVideoMaximumCorePercent > 0
        else { throw TraceAnalysisError.invalidBudget }
        return TraceBudgetSnapshot(manifest: manifest, contentHash: sha256(data))
    }
}

struct PresentationTraceEnvironment: Codable, Equatable {
    let generatedAt: String
    let hardwareModel: String
    let operatingSystem: String
    let instrumentsVersion: String
}

struct PresentationTraceReceipt: Codable, Equatable {
    let identity: PresentationTraceIdentity
    let environment: PresentationTraceEnvironment
    let requestedTransitions: Int
    let committedTransitions: Int
    let familyCoverage: PresentationTraceFamilyCoverage
    let hitchCount: Int
    let potentialHangCount: Int
    let intervals: [String: TraceIntervalMetric]
    let memory: PresentationTraceMemory
    let pausedSVGCPU: PresentationIdleCPUMetric
    let pausedVideoCPU: PresentationIdleCPUMetric
    let mainThreadBudget: TraceMainThreadBudget
    let profileBudget: TraceProfileBudget
    let idleBudget: TraceIdleBudget

    func validate(budget: TraceBudgetSnapshot, currentCommit: String) throws {
        try identity.validate(budget: budget, currentCommit: currentCommit)
        guard mainThreadBudget == budget.manifest.mainThread,
              profileBudget == budget.manifest.profile,
              idleBudget == budget.manifest.idle
        else { throw TraceAnalysisError.budgetIdentity }
        guard requestedTransitions > 0,
              committedTransitions == requestedTransitions
        else {
            throw TraceAnalysisError.commitCount(
                expected: requestedTransitions,
                actual: committedTransitions
            )
        }
        try familyCoverage.validate(expectedTransitions: requestedTransitions)
        guard hitchCount <= profileBudget.maximumAnimationHitches else {
            throw TraceAnalysisError.hitches(hitchCount)
        }
        guard potentialHangCount <= profileBudget.maximumPotentialHangs else {
            throw TraceAnalysisError.potentialHangs(potentialHangCount)
        }
        for name in [
            "CommitPresentation",
            "MakePresentationSurface",
            "UpdatePresentationSurface",
            "MountPresentation",
        ] {
            guard let metric = intervals[name] else {
                throw TraceAnalysisError.missingInterval(name)
            }
            try metric.validate()
            guard metric.maximumMilliseconds
                <= mainThreadBudget.presentationCommitMaximumMilliseconds
            else {
                throw TraceAnalysisError.commit(
                    name: name,
                    milliseconds: metric.maximumMilliseconds
                )
            }
        }
        if let update = intervals["UpdatePresentation"] {
            try update.validate()
            guard update.maximumMilliseconds
                <= mainThreadBudget.presentationCommitMaximumMilliseconds
            else {
                throw TraceAnalysisError.commit(
                    name: "UpdatePresentation",
                    milliseconds: update.maximumMilliseconds
                )
            }
        }
        for name in ["CommitPresentation", "MountPresentation"] {
            guard intervals[name]?.samplesMilliseconds.count == requestedTransitions else {
                throw TraceAnalysisError.commitCount(
                    expected: requestedTransitions,
                    actual: intervals[name]?.samplesMilliseconds.count ?? 0
                )
            }
        }
        for name in ["MakePresentationSurface", "UpdatePresentationSurface"] {
            guard let count = intervals[name]?.samplesMilliseconds.count,
                  count >= requestedTransitions
            else {
                throw TraceAnalysisError.surfaceCount(
                    name: name,
                    minimum: requestedTransitions,
                    actual: intervals[name]?.samplesMilliseconds.count ?? 0
                )
            }
        }
        guard let displayMetric = intervals["StateToDisplayPresentation"] else {
            throw TraceAnalysisError.missingInterval("StateToDisplayPresentation")
        }
        try displayMetric.validate()
        guard displayMetric.samplesMilliseconds.count == requestedTransitions else {
            throw TraceAnalysisError.commitCount(
                expected: requestedTransitions,
                actual: displayMetric.samplesMilliseconds.count
            )
        }
        for metric in intervals.values {
            try metric.validate()
        }
        try memory.validate(expectedSampleCount: requestedTransitions + 1)
        guard memory.peakIncreaseBytes <= profileBudget.peakResidentIncreaseBytes else {
            throw TraceAnalysisError.peakMemory(memory.peakIncreaseBytes)
        }
        guard memory.finalIncreaseBytes <= profileBudget.finalResidentIncreaseBytes else {
            throw TraceAnalysisError.finalMemory(memory.finalIncreaseBytes)
        }
        guard profileBudget.allowsMonotonicResidentGrowth || !memory.monotonicallyIncreasing else {
            throw TraceAnalysisError.monotonicMemory
        }
        try pausedSVGCPU.validate()
        try pausedVideoCPU.validate()
        guard pausedSVGCPU.p95CorePercent <= idleBudget.pausedSVGMaximumCorePercent else {
            throw TraceAnalysisError.idleCPU(
                family: "SVG",
                corePercent: pausedSVGCPU.p95CorePercent
            )
        }
        guard pausedVideoCPU.p95CorePercent <= idleBudget.pausedVideoMaximumCorePercent else {
            throw TraceAnalysisError.idleCPU(
                family: "video",
                corePercent: pausedVideoCPU.p95CorePercent
            )
        }
    }
}

enum TraceAnalysisError: LocalizedError {
    case invalidArguments
    case invalidBudget
    case budgetIdentity
    case corpusIdentity
    case commitIdentity
    case commitMismatch(expected: String, actual: String)
    case missingRows
    case missingInterval(String)
    case measurementScope(Int)
    case invalidMetric
    case invalidMemoryEvidence
    case invalidProcessCohort
    case invalidFamilyCoverage
    case invalidIdleCPUEvidence
    case commitCount(expected: Int, actual: Int)
    case surfaceCount(name: String, minimum: Int, actual: Int)
    case memorySampleCount(expected: Int, actual: Int)
    case hitches(Int)
    case potentialHangs(Int)
    case commit(name: String, milliseconds: Double)
    case peakMemory(UInt64)
    case finalMemory(UInt64)
    case monotonicMemory
    case idleCPU(family: String, corePercent: Double)
    case selfTest(String)

    var errorDescription: String? {
        switch self {
        case .invalidArguments:
            "usage: analyze-presentation-trace.swift POI_XML HITCHES_XML HANGS_XML BOUNDARY_RSS_JSONL CONTINUOUS_RSS_JSONL PROCESS_COHORT_JSON FAMILY_ACKS SVG_CPU_JSON VIDEO_CPU_JSON BUDGET_JSON CORPUS_DIRECTORY OUTPUT_JSON TRANSITIONS SAMPLE_INTERVAL_MILLISECONDS COMMIT INSTRUMENTS_VERSION"
        case .invalidBudget:
            "The release performance budget manifest is invalid."
        case .budgetIdentity:
            "The receipt does not contain the current release budget version and hash."
        case .corpusIdentity:
            "The receipt corpus hash is invalid."
        case .commitIdentity:
            "The receipt source revision is invalid."
        case let .commitMismatch(expected, actual):
            "The receipt belongs to commit \(actual); current commit is \(expected)."
        case .missingRows:
            "The trace contains no presentation intervals or RSS samples."
        case let .missingInterval(name):
            "The trace contains no \(name) interval."
        case let .measurementScope(count):
            "The trace contains \(count) measured-transition scopes; expected one."
        case .invalidMetric:
            "A trace interval metric is empty or inconsistent with its samples."
        case .invalidMemoryEvidence:
            "The resident-memory summary is inconsistent with its samples."
        case .invalidProcessCohort:
            "The resident-memory evidence omits the OneView app or a presentation-engine process."
        case .invalidFamilyCoverage:
            "The presentation trace does not contain every natural presentation family."
        case .invalidIdleCPUEvidence:
            "Paused presentation CPU evidence is empty or inconsistent."
        case let .commitCount(expected, actual):
            "The trace contains \(actual) commits for \(expected) requested transitions."
        case let .surfaceCount(name, minimum, actual):
            "The trace contains \(actual) \(name) samples; expected at least \(minimum)."
        case let .memorySampleCount(expected, actual):
            "The trace contains \(actual) RSS samples; expected \(expected)."
        case let .hitches(count):
            "The trace contains \(count) animation hitches."
        case let .potentialHangs(count):
            "The trace contains \(count) potential hangs."
        case let .commit(name, milliseconds):
            "\(name) maximum is \(milliseconds) ms."
        case let .peakMemory(bytes):
            "Peak resident-memory increase is \(bytes) bytes."
        case let .finalMemory(bytes):
            "Final resident-memory increase is \(bytes) bytes."
        case .monotonicMemory:
            "Resident memory increased at every sample."
        case let .idleCPU(family, corePercent):
            "Paused \(family) p95 CPU is \(corePercent)% of one core."
        case let .selfTest(message):
            "Trace analyzer self-test failed: \(message)"
        }
    }
}
