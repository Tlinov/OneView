import CryptoKit
import Darwin
import Foundation

struct TraceIntervalMetric: Codable, Equatable {
    let samplesMilliseconds: [Double]
    let p95Milliseconds: Double
    let maximumMilliseconds: Double

    func validate() throws {
        guard !samplesMilliseconds.isEmpty,
              samplesMilliseconds.allSatisfy({ $0.isFinite && $0 >= 0 })
        else { throw TraceAnalysisError.invalidMetric }
        let rebuilt = PresentationTraceAnalyzer.metric(samplesMilliseconds)
        guard rebuilt.p95Milliseconds == p95Milliseconds,
              rebuilt.maximumMilliseconds == maximumMilliseconds
        else { throw TraceAnalysisError.invalidMetric }
    }
}

struct PresentationTraceResidentSample: Codable, Equatable {
    let uptimeNanoseconds: UInt64
    let residentBytes: UInt64
    let processIDs: [Int32]

    func validate(processCohort: PresentationTraceProcessCohort) throws {
        let cohortProcessIDs = Set(processCohort.processes.map(\.processID))
        guard uptimeNanoseconds > 0,
              residentBytes > 0,
              processIDs == Array(Set(processIDs)).sorted(),
              processIDs.contains(processCohort.rootProcessID),
              Set(processIDs).isSubset(of: cohortProcessIDs),
              Set(processIDs).isDisjoint(with: processCohort.baselineEngineProcessIDs)
        else { throw TraceAnalysisError.invalidMemoryEvidence }
    }
}

struct PresentationTraceMemory: Codable, Equatable {
    let exactMountBoundarySamples: [PresentationTraceResidentSample]
    let continuousSamples: [PresentationTraceResidentSample]
    let continuousSampleIntervalMilliseconds: UInt32
    let continuousMaximumGapMilliseconds: Double
    let continuousP95GapMilliseconds: Double
    let continuousMissedDeadlineCount: Int
    let baselineBytes: UInt64
    let continuousPeakBytes: UInt64
    let finalBytes: UInt64
    let peakIncreaseBytes: UInt64
    let finalIncreaseBytes: UInt64
    let monotonicallyIncreasing: Bool
    let processCohort: PresentationTraceProcessCohort

    func validate(expectedSampleCount: Int) throws {
        guard exactMountBoundarySamples.count == expectedSampleCount,
              continuousSampleIntervalMilliseconds >= 10,
              continuousSampleIntervalMilliseconds <= 20,
              let first = exactMountBoundarySamples.first,
              let last = exactMountBoundarySamples.last,
              let firstContinuous = continuousSamples.first,
              let lastContinuous = continuousSamples.last
        else {
            throw TraceAnalysisError.memorySampleCount(
                expected: expectedSampleCount,
                actual: exactMountBoundarySamples.count
            )
        }
        try processCohort.validate()
        for sample in exactMountBoundarySamples + continuousSamples {
            try sample.validate(processCohort: processCohort)
        }
        guard Self.hasStrictlyIncreasingTimestamps(continuousSamples),
              Self.hasStrictlyIncreasingTimestamps(exactMountBoundarySamples),
              firstContinuous.uptimeNanoseconds <= first.uptimeNanoseconds,
              lastContinuous.uptimeNanoseconds >= last.uptimeNanoseconds,
              exactMountBoundarySamples.allSatisfy(continuousSamples.contains)
        else { throw TraceAnalysisError.invalidMemoryEvidence }
        let boundaryBytes = exactMountBoundarySamples.map(\.residentBytes)
        let peak = continuousSamples.map(\.residentBytes).max() ?? first.residentBytes
        let monotonic = Self.isMonotonicGrowth(boundaryBytes)
        let coverageSamples = continuousSamples.filter {
            $0.uptimeNanoseconds >= first.uptimeNanoseconds
                && $0.uptimeNanoseconds <= last.uptimeNanoseconds
        }
        let gapMilliseconds = Self.gapMilliseconds(coverageSamples)
        let maximumGap = gapMilliseconds.max() ?? 0
        let p95Gap = Self.p95(gapMilliseconds)
        let missedDeadlineCount = gapMilliseconds.count {
            $0 > Double(continuousSampleIntervalMilliseconds * 2)
        }
        let maximumAllowedGap = Double(continuousSampleIntervalMilliseconds * 4)
        let coveredNanoseconds = last.uptimeNanoseconds - first.uptimeNanoseconds
        let maximumAllowedGapNanoseconds = UInt64(maximumAllowedGap * 1_000_000)
        let minimumCoverageCount = Int(
            (coveredNanoseconds + maximumAllowedGapNanoseconds - 1)
                / maximumAllowedGapNanoseconds
        ) + 1
        guard baselineBytes == first.residentBytes,
              finalBytes == last.residentBytes,
              continuousPeakBytes == peak,
              continuousMaximumGapMilliseconds == maximumGap,
              continuousP95GapMilliseconds == p95Gap,
              continuousMissedDeadlineCount == missedDeadlineCount,
              maximumGap <= maximumAllowedGap,
              coverageSamples.count >= minimumCoverageCount,
              peakIncreaseBytes == Self.increase(from: first.residentBytes, to: peak),
              finalIncreaseBytes == Self.increase(
                  from: first.residentBytes,
                  to: last.residentBytes
              ),
              monotonicallyIncreasing == monotonic
        else { throw TraceAnalysisError.invalidMemoryEvidence }
    }

    static func isMonotonicGrowth(_ samples: [UInt64]) -> Bool {
        guard samples.count > 2, let first = samples.first, let last = samples.last,
              last > first
        else { return false }
        return zip(samples, samples.dropFirst()).allSatisfy { $1 >= $0 }
    }

    private static func hasStrictlyIncreasingTimestamps(
        _ samples: [PresentationTraceResidentSample]
    ) -> Bool {
        zip(samples, samples.dropFirst()).allSatisfy {
            $1.uptimeNanoseconds > $0.uptimeNanoseconds
        }
    }

    static func gapMilliseconds(
        _ samples: [PresentationTraceResidentSample]
    ) -> [Double] {
        zip(samples, samples.dropFirst()).map {
            guard $1.uptimeNanoseconds > $0.uptimeNanoseconds else { return -1 }
            let milliseconds = Double($1.uptimeNanoseconds - $0.uptimeNanoseconds) / 1_000_000
            return (milliseconds * 100).rounded() / 100
        }
    }

    static func p95(_ samples: [Double]) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sorted = samples.sorted()
        let index = max(Int(ceil(Double(sorted.count) * 0.95)) - 1, 0)
        return sorted[index]
    }

    private static func increase(from baseline: UInt64, to value: UInt64) -> UInt64 {
        value > baseline ? value - baseline : 0
    }
}

struct PresentationTraceProcess: Codable, Equatable {
    let processID: Int32
    let command: String
}

struct PresentationTraceProcessCohort: Codable, Equatable {
    let rootProcessID: Int32
    let baselineEngineProcessIDs: [Int32]
    let processes: [PresentationTraceProcess]
    let processScope: String

    func validate() throws {
        let processIDs = processes.map(\.processID)
        guard rootProcessID > 0,
              processScope
              == "OneView root plus presentation-engine processes absent from the clean prelaunch baseline",
              processIDs.contains(rootProcessID),
              processIDs.contains(where: { $0 != rootProcessID }),
              Set(processIDs).count == processIDs.count,
              Set(processIDs).isDisjoint(with: baselineEngineProcessIDs),
              processes.allSatisfy({ $0.processID > 0 && !$0.command.isEmpty })
        else { throw TraceAnalysisError.invalidProcessCohort }
    }
}

struct PresentationTraceFamilyMount: Codable, Equatable {
    let targetOrdinal: Int
    let expectedFamily: String
    let actualFamily: String
}

struct PresentationTraceFamilyCoverage: Codable, Equatable {
    let mounts: [PresentationTraceFamilyMount]
    let counts: [String: Int]

    func validate(expectedTransitions: Int) throws {
        let expectedOrdinals = Self.expectedBounceOrdinals(transitions: expectedTransitions)
        let familyByOrdinal = Dictionary(
            mounts.map { ($0.targetOrdinal, $0.actualFamily) },
            uniquingKeysWith: { first, _ in first }
        )
        let ordinalsByFamily = Dictionary(
            mounts.map { ($0.actualFamily, $0.targetOrdinal) },
            uniquingKeysWith: { first, _ in first }
        )
        guard mounts.map(\.targetOrdinal) == expectedOrdinals,
              mounts.allSatisfy({ $0.expectedFamily == $0.actualFamily }),
              Set(mounts.map(\.targetOrdinal)) == Set(0 ..< 6),
              familyByOrdinal.count == 6,
              ordinalsByFamily.count == 6,
              mounts.allSatisfy({ familyByOrdinal[$0.targetOrdinal] == $0.actualFamily }),
              mounts.allSatisfy({ ordinalsByFamily[$0.actualFamily] == $0.targetOrdinal }),
              Set(counts.keys) == Set(mounts.map(\.actualFamily)),
              counts.count == 6,
              counts.values.allSatisfy({ $0 > 0 }),
              counts.values.reduce(0, +) == expectedTransitions,
              counts == Dictionary(grouping: mounts, by: \.actualFamily).mapValues(\.count)
        else { throw TraceAnalysisError.invalidFamilyCoverage }
    }

    static func expectedBounceOrdinals(transitions: Int) -> [Int] {
        guard transitions == 20 else { return [] }
        let targetOrdinals = [1, 2, 3, 4, 5, 4, 3, 2, 1, 0]
        return targetOrdinals + targetOrdinals
    }
}

struct PresentationIdleCPUMetric: Codable, Equatable {
    let rootProcessID: Int32
    let bundleIdentifier: String
    let baselineEngineProcessIDs: [Int32]
    let sampleIntervalMilliseconds: UInt32
    let processScope: String
    let samplesCorePercent: [Double]
    let p95CorePercent: Double

    init(_ receipt: IdleCPUProcessReceipt) {
        rootProcessID = receipt.rootProcessID
        bundleIdentifier = receipt.bundleIdentifier
        baselineEngineProcessIDs = receipt.baselineEngineProcessIDs
        sampleIntervalMilliseconds = receipt.sampleIntervalMilliseconds
        processScope = receipt.processScope
        let rounded = receipt.samplesCorePercent.map { ($0 * 100).rounded() / 100 }
        samplesCorePercent = rounded
        p95CorePercent = Self.p95(rounded)
    }

    func validate() throws {
        guard rootProcessID > 0,
              bundleIdentifier == "com.oneview.viewer",
              baselineEngineProcessIDs.allSatisfy({ $0 > 0 }),
              baselineEngineProcessIDs == Array(Set(baselineEngineProcessIDs)).sorted(),
              sampleIntervalMilliseconds > 0,
              !processScope.isEmpty,
              !samplesCorePercent.isEmpty,
              samplesCorePercent.allSatisfy({ $0.isFinite && $0 >= 0 }),
              p95CorePercent == Self.p95(samplesCorePercent)
        else { throw TraceAnalysisError.invalidIdleCPUEvidence }
    }

    private static func p95(_ samples: [Double]) -> Double {
        let sorted = samples.sorted()
        let index = max(Int(ceil(Double(sorted.count) * 0.95)) - 1, 0)
        return sorted[index]
    }
}

struct IdleCPUProcessReceipt: Codable {
    let rootProcessID: Int32
    let bundleIdentifier: String
    let baselineEngineProcessIDs: [Int32]
    let sampleIntervalMilliseconds: UInt32
    let processScope: String
    let samplesCorePercent: [Double]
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
            "UpdatePresentation",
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
        for name in ["MakePresentationSurface", "MountPresentation"] {
            guard intervals[name]?.samplesMilliseconds.count == requestedTransitions else {
                throw TraceAnalysisError.commitCount(
                    expected: requestedTransitions,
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
    case invalidMetric
    case invalidMemoryEvidence
    case invalidProcessCohort
    case invalidFamilyCoverage
    case invalidIdleCPUEvidence
    case commitCount(expected: Int, actual: Int)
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

struct PresentationTraceAnalyzer {
    private struct ResolvedValue {
        let raw: String
        let formatted: String
    }

    private struct BeginInterval {
        let name: String
        let nanoseconds: UInt64
    }

    func analyze(
        pointsOfInterestURL: URL,
        hitchesURL: URL,
        hangsURL: URL,
        boundaryRSSURL: URL,
        continuousRSSURL: URL,
        processCohortURL: URL,
        familyAcknowledgementsURL: URL,
        svgCPUURL: URL,
        videoCPUURL: URL,
        budgetURL: URL,
        corpusDirectory: URL,
        requestedTransitions: Int,
        continuousSampleIntervalMilliseconds: UInt32,
        reportedCommit: String,
        currentCommit: String,
        instrumentsVersion: String
    ) throws -> PresentationTraceReceipt {
        let budget = try TraceBudgetCatalog.load(from: budgetURL)
        let pointsDocument = try XMLDocument(contentsOf: pointsOfInterestURL)
        let references = try referenceValues(in: pointsDocument)
        let rows = try pointsDocument.nodes(forXPath: "//row").compactMap { $0 as? XMLElement }
        var beginnings: [String: BeginInterval] = [:]
        var intervals: [String: [Double]] = [:]

        for row in rows {
            guard let eventType = value(named: "event-type", in: row, references: references)?.formatted,
                  let identifier = value(
                      named: "os-signpost-identifier",
                      in: row,
                      references: references
                  )?.raw,
                  let name = value(named: "signpost-name", in: row, references: references)?.formatted,
                  let time = value(named: "event-time", in: row, references: references)?.raw,
                  let nanoseconds = UInt64(time)
            else { continue }

            switch eventType {
            case "Begin":
                beginnings[identifier] = BeginInterval(name: name, nanoseconds: nanoseconds)
            case "End":
                guard let beginning = beginnings.removeValue(forKey: identifier),
                      beginning.name == name,
                      nanoseconds >= beginning.nanoseconds
                else { continue }
                intervals[name, default: []].append(
                    Double(nanoseconds - beginning.nanoseconds) / 1_000_000
                )
            default:
                continue
            }
        }

        let boundarySamples = try residentSamples(at: boundaryRSSURL)
        let continuousSamples = try residentSamples(at: continuousRSSURL)
        guard !rows.isEmpty,
              let baseline = boundarySamples.first?.residentBytes,
              let final = boundarySamples.last?.residentBytes,
              let continuousPeak = continuousSamples.map(\.residentBytes).max()
        else {
            throw TraceAnalysisError.missingRows
        }
        let monotonicallyIncreasing = PresentationTraceMemory.isMonotonicGrowth(
            boundarySamples.map(\.residentBytes)
        )
        let coverageSamples = continuousSamples.filter {
            $0.uptimeNanoseconds >= boundarySamples[0].uptimeNanoseconds
                && $0.uptimeNanoseconds <= boundarySamples[boundarySamples.count - 1]
                .uptimeNanoseconds
        }
        let continuousGaps = PresentationTraceMemory.gapMilliseconds(coverageSamples)
        let familyCoverage = try familyCoverage(at: familyAcknowledgementsURL)
        let processCohort = try JSONDecoder().decode(
            PresentationTraceProcessCohort.self,
            from: Data(contentsOf: processCohortURL, options: .mappedIfSafe)
        )
        let metrics = intervals.mapValues(Self.metric)
        let identity = try PresentationTraceIdentity(
            budgetSchemaVersion: budget.manifest.schemaVersion,
            budgetHash: budget.contentHash,
            corpusHash: corpusHash(directory: corpusDirectory),
            commit: reportedCommit.lowercased()
        )
        let receipt = try PresentationTraceReceipt(
            identity: identity,
            environment: PresentationTraceEnvironment(
                generatedAt: ISO8601DateFormatter().string(from: Date()),
                hardwareModel: Self.hardwareModel(),
                operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
                instrumentsVersion: instrumentsVersion
            ),
            requestedTransitions: requestedTransitions,
            committedTransitions: metrics["MountPresentation"]?.samplesMilliseconds.count ?? 0,
            familyCoverage: familyCoverage,
            hitchCount: rowCount(in: hitchesURL),
            potentialHangCount: rowCount(in: hangsURL),
            intervals: metrics,
            memory: PresentationTraceMemory(
                exactMountBoundarySamples: boundarySamples,
                continuousSamples: continuousSamples,
                continuousSampleIntervalMilliseconds: continuousSampleIntervalMilliseconds,
                continuousMaximumGapMilliseconds: continuousGaps.max() ?? 0,
                continuousP95GapMilliseconds: PresentationTraceMemory.p95(continuousGaps),
                continuousMissedDeadlineCount: continuousGaps.count(where: {
                    $0 > Double(continuousSampleIntervalMilliseconds * 2)
                }),
                baselineBytes: baseline,
                continuousPeakBytes: continuousPeak,
                finalBytes: final,
                peakIncreaseBytes: continuousPeak > baseline ? continuousPeak - baseline : 0,
                finalIncreaseBytes: final > baseline ? final - baseline : 0,
                monotonicallyIncreasing: monotonicallyIncreasing,
                processCohort: processCohort
            ),
            pausedSVGCPU: PresentationIdleCPUMetric(idleCPUReceipt(at: svgCPUURL)),
            pausedVideoCPU: PresentationIdleCPUMetric(idleCPUReceipt(at: videoCPUURL)),
            mainThreadBudget: budget.manifest.mainThread,
            profileBudget: budget.manifest.profile,
            idleBudget: budget.manifest.idle
        )
        try receipt.validate(budget: budget, currentCommit: currentCommit)
        return receipt
    }

    private func referenceValues(in document: XMLDocument) throws -> [String: ResolvedValue] {
        var references: [String: ResolvedValue] = [:]
        for case let element as XMLElement in try document.nodes(forXPath: "//*[@id]") {
            guard let id = element.attribute(forName: "id")?.stringValue else { continue }
            references[id] = ResolvedValue(
                raw: element.stringValue ?? "",
                formatted: element.attribute(forName: "fmt")?.stringValue
                    ?? element.stringValue
                    ?? ""
            )
        }
        return references
    }

    private func value(
        named name: String,
        in row: XMLElement,
        references: [String: ResolvedValue]
    ) -> ResolvedValue? {
        guard let element = row.elements(forName: name).first else { return nil }
        if let reference = element.attribute(forName: "ref")?.stringValue {
            return references[reference]
        }
        return ResolvedValue(
            raw: element.stringValue ?? "",
            formatted: element.attribute(forName: "fmt")?.stringValue
                ?? element.stringValue
                ?? ""
        )
    }

    private func rowCount(in url: URL) throws -> Int {
        try XMLDocument(contentsOf: url).nodes(forXPath: "//row").count
    }

    private func idleCPUReceipt(at url: URL) throws -> IdleCPUProcessReceipt {
        try JSONDecoder().decode(
            IdleCPUProcessReceipt.self,
            from: Data(contentsOf: url, options: .mappedIfSafe)
        )
    }

    private func residentSamples(at url: URL) throws -> [PresentationTraceResidentSample] {
        try sampleLines(at: url).map { line in
            do {
                return try JSONDecoder().decode(
                    PresentationTraceResidentSample.self,
                    from: Data(line.utf8)
                )
            } catch {
                throw TraceAnalysisError.invalidMemoryEvidence
            }
        }
    }

    private func familyCoverage(at url: URL) throws -> PresentationTraceFamilyCoverage {
        var mounts: [PresentationTraceFamilyMount] = []
        var counts: [String: Int] = [:]
        for line in try sampleLines(at: url) {
            let fields = line.split(separator: "|", omittingEmptySubsequences: false)
            guard fields.count == 3,
                  let targetOrdinal = Int(fields[0])
            else {
                throw TraceAnalysisError.invalidFamilyCoverage
            }
            let mount = PresentationTraceFamilyMount(
                targetOrdinal: targetOrdinal,
                expectedFamily: String(fields[1]),
                actualFamily: String(fields[2])
            )
            mounts.append(mount)
            counts[mount.actualFamily, default: 0] += 1
        }
        return PresentationTraceFamilyCoverage(mounts: mounts, counts: counts)
    }

    private func sampleLines(at url: URL) throws -> [String] {
        try String(contentsOf: url, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func metric(_ samples: [Double]) -> TraceIntervalMetric {
        let rounded = samples.map { ($0 * 100).rounded() / 100 }
        let sorted = rounded.sorted()
        let p95Index = max(Int(ceil(Double(sorted.count) * 0.95)) - 1, 0)
        return TraceIntervalMetric(
            samplesMilliseconds: rounded,
            p95Milliseconds: sorted[p95Index],
            maximumMilliseconds: sorted.last ?? 0
        )
    }

    private static func hardwareModel() -> String {
        var length = 0
        guard sysctlbyname("hw.model", nil, &length, nil, 0) == 0 else { return "unknown" }
        var bytes = [CChar](repeating: 0, count: length)
        guard sysctlbyname("hw.model", &bytes, &length, nil, 0) == 0 else { return "unknown" }
        return String(
            bytes: bytes.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) },
            encoding: .utf8
        ) ?? "unknown"
    }
}

func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func corpusHash(directory: URL) throws -> String {
    guard let enumerator = FileManager.default.enumerator(
        at: directory,
        includingPropertiesForKeys: [.isRegularFileKey],
        options: [.skipsHiddenFiles]
    ) else { throw TraceAnalysisError.corpusIdentity }
    let files = try enumerator.compactMap { value -> URL? in
        guard let url = value as? URL,
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { return nil }
        return url
    }
    guard !files.isEmpty else { throw TraceAnalysisError.corpusIdentity }
    let components = try files.map { url in
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let relativePath = String(url.path.dropFirst(directory.path.count + 1))
        return "\(relativePath)|\(data.count)|\(sha256(data))"
    }.sorted()
    let canonical = components.map { "\($0.utf8.count):\($0)" }.joined(separator: "\n")
    return sha256(Data(canonical.utf8))
}

func repositoryCommit(from url: URL) throws -> String {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", url.path, "rev-parse", "--verify", "HEAD"]
    process.standardOutput = output
    process.standardError = Pipe()
    try process.run()
    process.waitUntilExit()
    let revision = String(
        decoding: output.fileHandleForReading.readDataToEndOfFile(),
        as: UTF8.self
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    guard process.terminationStatus == 0, PresentationTraceIdentity.isRevision(revision) else {
        throw TraceAnalysisError.commitIdentity
    }
    return revision.lowercased()
}

func write(_ receipt: PresentationTraceReceipt, to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try encoder.encode(receipt).write(to: url, options: .atomic)
}

func runSelfTest() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("oneview-trace-analyzer-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let budgetURL = root.appendingPathComponent(
        "Sources/OneView/Resources/ReleasePerformanceBudgets.json"
    )
    let commit = try repositoryCommit(from: root)
    let fixtures = try makeSelfTestFixtures(in: directory)
    let analyzer = PresentationTraceAnalyzer()
    let receipt = try analyzer.analyze(
        pointsOfInterestURL: fixtures.points,
        hitchesURL: fixtures.hitches,
        hangsURL: fixtures.hangs,
        boundaryRSSURL: fixtures.boundaryRSS,
        continuousRSSURL: fixtures.continuousRSS,
        processCohortURL: fixtures.processCohort,
        familyAcknowledgementsURL: fixtures.familyAcknowledgements,
        svgCPUURL: fixtures.svgCPU,
        videoCPUURL: fixtures.videoCPU,
        budgetURL: budgetURL,
        corpusDirectory: fixtures.corpus,
        requestedTransitions: 20,
        continuousSampleIntervalMilliseconds: 15,
        reportedCommit: commit,
        currentCommit: commit,
        instrumentsVersion: "self-test"
    )
    guard receipt.committedTransitions == 20,
          receipt.intervals["CommitPresentation"]?.maximumMilliseconds == 0.5,
          receipt.intervals["MakePresentationSurface"]?.samplesMilliseconds.count == 20,
          receipt.intervals["MakePresentationSurface"]?.maximumMilliseconds == 0.3,
          receipt.intervals["MountPresentation"]?.samplesMilliseconds.count == 20,
          receipt.intervals["MountPresentation"]?.maximumMilliseconds == 0.4,
          receipt.intervals["StateToDisplayPresentation"]?.samplesMilliseconds.count == 20,
          receipt.intervals["UpdatePresentation"]?.samplesMilliseconds.count == 2,
          receipt.pausedSVGCPU.p95CorePercent == 0.2,
          receipt.familyCoverage.counts.count == 6,
          receipt.familyCoverage.mounts.count == 20,
          receipt.memory.processCohort.processes.count == 2,
          receipt.memory.exactMountBoundarySamples.count == 21,
          receipt.memory.continuousPeakBytes == 102_000_000,
          receipt.memory.continuousMaximumGapMilliseconds == 15,
          !receipt.memory.monotonicallyIncreasing
    else { throw TraceAnalysisError.selfTest("valid receipt changed") }

    try expectFailure("potential hangs were accepted") {
        try Data("<trace-query-result><row/></trace-query-result>".utf8)
            .write(to: fixtures.hangs, options: .atomic)
        _ = try analyzer.analyze(
            pointsOfInterestURL: fixtures.points,
            hitchesURL: fixtures.hitches,
            hangsURL: fixtures.hangs,
            boundaryRSSURL: fixtures.boundaryRSS,
            continuousRSSURL: fixtures.continuousRSS,
            processCohortURL: fixtures.processCohort,
            familyAcknowledgementsURL: fixtures.familyAcknowledgements,
            svgCPUURL: fixtures.svgCPU,
            videoCPUURL: fixtures.videoCPU,
            budgetURL: budgetURL,
            corpusDirectory: fixtures.corpus,
            requestedTransitions: 20,
            continuousSampleIntervalMilliseconds: 15,
            reportedCommit: commit,
            currentCommit: commit,
            instrumentsVersion: "self-test"
        )
    }
    try Data("<trace-query-result><node/></trace-query-result>".utf8)
        .write(to: fixtures.hangs, options: .atomic)

    try expectFailure("paused SVG CPU over budget was accepted") {
        try writeIdleCPUFixture([1.01], to: fixtures.svgCPU)
        _ = try analyzer.analyze(
            pointsOfInterestURL: fixtures.points,
            hitchesURL: fixtures.hitches,
            hangsURL: fixtures.hangs,
            boundaryRSSURL: fixtures.boundaryRSS,
            continuousRSSURL: fixtures.continuousRSS,
            processCohortURL: fixtures.processCohort,
            familyAcknowledgementsURL: fixtures.familyAcknowledgements,
            svgCPUURL: fixtures.svgCPU,
            videoCPUURL: fixtures.videoCPU,
            budgetURL: budgetURL,
            corpusDirectory: fixtures.corpus,
            requestedTransitions: 20,
            continuousSampleIntervalMilliseconds: 15,
            reportedCommit: commit,
            currentCommit: commit,
            instrumentsVersion: "self-test"
        )
    }
    try writeIdleCPUFixture([0.2, 0.1], to: fixtures.svgCPU)

    guard PresentationTraceMemory.isMonotonicGrowth([100, 110, 110, 120]),
          !PresentationTraceMemory.isMonotonicGrowth([100, 110, 109, 120]),
          !PresentationTraceMemory.isMonotonicGrowth([100, 100, 100, 100])
    else { throw TraceAnalysisError.selfTest("plateau memory growth detection changed") }

    let validFamilyEvidence = try Data(contentsOf: fixtures.familyAcknowledgements)
    try Data("0|raster|raster\n".utf8).write(
        to: fixtures.familyAcknowledgements,
        options: .atomic
    )
    try expectFailure("partial natural-family coverage was accepted") {
        _ = try analyzer.analyze(
            pointsOfInterestURL: fixtures.points,
            hitchesURL: fixtures.hitches,
            hangsURL: fixtures.hangs,
            boundaryRSSURL: fixtures.boundaryRSS,
            continuousRSSURL: fixtures.continuousRSS,
            processCohortURL: fixtures.processCohort,
            familyAcknowledgementsURL: fixtures.familyAcknowledgements,
            svgCPUURL: fixtures.svgCPU,
            videoCPUURL: fixtures.videoCPU,
            budgetURL: budgetURL,
            corpusDirectory: fixtures.corpus,
            requestedTransitions: 20,
            continuousSampleIntervalMilliseconds: 15,
            reportedCommit: commit,
            currentCommit: commit,
            instrumentsVersion: "self-test"
        )
    }
    try validFamilyEvidence.write(to: fixtures.familyAcknowledgements, options: .atomic)

    var reorderedFamilyLines = String(decoding: validFamilyEvidence, as: UTF8.self)
        .split(whereSeparator: \.isNewline)
        .map(String.init)
    reorderedFamilyLines.swapAt(0, 1)
    try Data((reorderedFamilyLines.joined(separator: "\n") + "\n").utf8).write(
        to: fixtures.familyAcknowledgements,
        options: .atomic
    )
    try expectFailure("a reordered family bounce was accepted") {
        _ = try analyzer.analyze(
            pointsOfInterestURL: fixtures.points,
            hitchesURL: fixtures.hitches,
            hangsURL: fixtures.hangs,
            boundaryRSSURL: fixtures.boundaryRSS,
            continuousRSSURL: fixtures.continuousRSS,
            processCohortURL: fixtures.processCohort,
            familyAcknowledgementsURL: fixtures.familyAcknowledgements,
            svgCPUURL: fixtures.svgCPU,
            videoCPUURL: fixtures.videoCPU,
            budgetURL: budgetURL,
            corpusDirectory: fixtures.corpus,
            requestedTransitions: 20,
            continuousSampleIntervalMilliseconds: 15,
            reportedCommit: commit,
            currentCommit: commit,
            instrumentsVersion: "self-test"
        )
    }
    try validFamilyEvidence.write(to: fixtures.familyAcknowledgements, options: .atomic)

    var splitOrdinalMounts = receipt.familyCoverage.mounts
    guard let repeatedOrdinalIndex = splitOrdinalMounts.indices.last(where: {
        splitOrdinalMounts[$0].targetOrdinal == 1
    }) else { throw TraceAnalysisError.selfTest("family fixture lost ordinal 1") }
    splitOrdinalMounts[repeatedOrdinalIndex] = PresentationTraceFamilyMount(
        targetOrdinal: 1,
        expectedFamily: "alternate-family-1",
        actualFamily: "alternate-family-1"
    )
    try expectFailure("two family names for one ordinal were accepted") {
        try PresentationTraceFamilyCoverage(
            mounts: splitOrdinalMounts,
            counts: Dictionary(grouping: splitOrdinalMounts, by: \.actualFamily)
                .mapValues(\.count)
        ).validate(expectedTransitions: 20)
    }

    var mismatchedMounts = receipt.familyCoverage.mounts
    let firstMount = mismatchedMounts[0]
    mismatchedMounts[0] = PresentationTraceFamilyMount(
        targetOrdinal: firstMount.targetOrdinal,
        expectedFamily: firstMount.expectedFamily,
        actualFamily: "unexpected-family"
    )
    try expectFailure("an expected/actual family mismatch was accepted") {
        try PresentationTraceFamilyCoverage(
            mounts: mismatchedMounts,
            counts: Dictionary(grouping: mismatchedMounts, by: \.actualFamily)
                .mapValues(\.count)
        ).validate(expectedTransitions: 20)
    }

    let reusedFamilyMounts = receipt.familyCoverage.mounts.map { mount in
        guard mount.targetOrdinal == 2 else { return mount }
        return PresentationTraceFamilyMount(
            targetOrdinal: mount.targetOrdinal,
            expectedFamily: "family-1",
            actualFamily: "family-1"
        )
    }
    try expectFailure("one family name reused by two ordinals was accepted") {
        try PresentationTraceFamilyCoverage(
            mounts: reusedFamilyMounts,
            counts: Dictionary(grouping: reusedFamilyMounts, by: \.actualFamily)
                .mapValues(\.count)
        ).validate(expectedTransitions: 20)
    }

    let delayThreshold = receipt.memory.continuousSamples.count / 2
    let delayedContinuous = receipt.memory.continuousSamples.enumerated().map { index, sample in
        PresentationTraceResidentSample(
            uptimeNanoseconds: sample.uptimeNanoseconds
                + (index >= delayThreshold ? 200_000_000 : 0),
            residentBytes: sample.residentBytes,
            processIDs: sample.processIDs
        )
    }
    let delayedBoundaries = receipt.memory.exactMountBoundarySamples.map { boundary in
        let delayed = boundary.uptimeNanoseconds
            >= receipt.memory.continuousSamples[delayThreshold].uptimeNanoseconds
        return PresentationTraceResidentSample(
            uptimeNanoseconds: boundary.uptimeNanoseconds + (delayed ? 200_000_000 : 0),
            residentBytes: boundary.residentBytes,
            processIDs: boundary.processIDs
        )
    }
    let delayedGaps = PresentationTraceMemory.gapMilliseconds(delayedContinuous.filter {
        $0.uptimeNanoseconds >= delayedBoundaries[0].uptimeNanoseconds
            && $0.uptimeNanoseconds <= delayedBoundaries[delayedBoundaries.count - 1]
            .uptimeNanoseconds
    })
    let delayedMemory = PresentationTraceMemory(
        exactMountBoundarySamples: delayedBoundaries,
        continuousSamples: delayedContinuous,
        continuousSampleIntervalMilliseconds: 15,
        continuousMaximumGapMilliseconds: delayedGaps.max() ?? 0,
        continuousP95GapMilliseconds: PresentationTraceMemory.p95(delayedGaps),
        continuousMissedDeadlineCount: delayedGaps.count(where: { $0 > 30 }),
        baselineBytes: receipt.memory.baselineBytes,
        continuousPeakBytes: receipt.memory.continuousPeakBytes,
        finalBytes: receipt.memory.finalBytes,
        peakIncreaseBytes: receipt.memory.peakIncreaseBytes,
        finalIncreaseBytes: receipt.memory.finalIncreaseBytes,
        monotonicallyIncreasing: receipt.memory.monotonicallyIncreasing,
        processCohort: receipt.memory.processCohort
    )
    try expectFailure("a 200 ms continuous RSS sampling gap was accepted") {
        try delayedMemory.validate(expectedSampleCount: 21)
    }

    let otherCommit = commit.first == "0"
        ? String(repeating: "1", count: commit.count)
        : String(repeating: "0", count: commit.count)
    try expectFailure("receipt from another commit was accepted") {
        try receipt.validate(
            budget: TraceBudgetCatalog.load(from: budgetURL),
            currentCommit: otherCommit
        )
    }
}

private struct SelfTestFixtures {
    let points: URL
    let hitches: URL
    let hangs: URL
    let boundaryRSS: URL
    let continuousRSS: URL
    let processCohort: URL
    let familyAcknowledgements: URL
    let svgCPU: URL
    let videoCPU: URL
    let corpus: URL
}

private func makeSelfTestFixtures(in directory: URL) throws -> SelfTestFixtures {
    var rows = ""
    var nanoseconds: UInt64 = 1_000_000
    for index in 0 ..< 20 {
        rows += traceRow(
            time: nanoseconds,
            event: "Begin",
            identifier: "commit-\(index)",
            name: "CommitPresentation"
        )
        nanoseconds += 500_000
        rows += traceRow(
            time: nanoseconds,
            event: "End",
            identifier: "commit-\(index)",
            name: "CommitPresentation"
        )
        rows += traceRow(
            time: nanoseconds,
            event: "Begin",
            identifier: "display-\(index)",
            name: "StateToDisplayPresentation"
        )
        nanoseconds += 1_000_000
        rows += traceRow(
            time: nanoseconds,
            event: "End",
            identifier: "display-\(index)",
            name: "StateToDisplayPresentation"
        )
        rows += traceRow(
            time: nanoseconds,
            event: "Begin",
            identifier: "make-surface-\(index)",
            name: "MakePresentationSurface"
        )
        nanoseconds += 300_000
        rows += traceRow(
            time: nanoseconds,
            event: "End",
            identifier: "make-surface-\(index)",
            name: "MakePresentationSurface"
        )
        rows += traceRow(
            time: nanoseconds,
            event: "Begin",
            identifier: "mount-\(index)",
            name: "MountPresentation"
        )
        nanoseconds += 400_000
        rows += traceRow(
            time: nanoseconds,
            event: "End",
            identifier: "mount-\(index)",
            name: "MountPresentation"
        )
        nanoseconds += 1_000_000
    }
    for index in 0 ..< 2 {
        rows += traceRow(
            time: nanoseconds,
            event: "Begin",
            identifier: "update-\(index)",
            name: "UpdatePresentation"
        )
        nanoseconds += 250_000
        rows += traceRow(
            time: nanoseconds,
            event: "End",
            identifier: "update-\(index)",
            name: "UpdatePresentation"
        )
    }
    let points = directory.appendingPathComponent("points.xml")
    let hitches = directory.appendingPathComponent("hitches.xml")
    let hangs = directory.appendingPathComponent("hangs.xml")
    let boundaryRSS = directory.appendingPathComponent("rss-boundaries.jsonl")
    let continuousRSS = directory.appendingPathComponent("rss-continuous.jsonl")
    let processCohort = directory.appendingPathComponent("process-cohort.json")
    let familyAcknowledgements = directory.appendingPathComponent("families.txt")
    let svgCPU = directory.appendingPathComponent("svg-cpu.json")
    let videoCPU = directory.appendingPathComponent("video-cpu.json")
    let corpus = directory.appendingPathComponent("Corpus", isDirectory: true)
    try FileManager.default.createDirectory(at: corpus, withIntermediateDirectories: true)
    try Data("fixture".utf8).write(to: corpus.appendingPathComponent("fixture.txt"))
    try Data("<trace-query-result><node>\(rows)</node></trace-query-result>".utf8)
        .write(to: points)
    try Data("<trace-query-result><node/></trace-query-result>".utf8).write(to: hitches)
    try Data("<trace-query-result><node/></trace-query-result>".utf8).write(to: hangs)
    let continuousSamples = (0 ... 60).map { index in
        PresentationTraceResidentSample(
            uptimeNanoseconds: 1_000_000_000 + UInt64(index) * 15_000_000,
            residentBytes: index.isMultiple(of: 7)
                ? 102_000_000
                : (index.isMultiple(of: 3) ? 100_000_000 : 101_000_000),
            processIDs: [42, 43]
        )
    }
    let boundarySamples = stride(from: 0, through: 60, by: 3).map {
        continuousSamples[$0]
    }
    try writeResidentSamples(boundarySamples, to: boundaryRSS)
    try writeResidentSamples(continuousSamples, to: continuousRSS)
    try JSONEncoder().encode(PresentationTraceProcessCohort(
        rootProcessID: 42,
        baselineEngineProcessIDs: [7, 11],
        processes: [
            PresentationTraceProcess(processID: 42, command: "/Applications/OneView.app/Contents/MacOS/OneView"),
            PresentationTraceProcess(processID: 43, command: "com.apple.WebKit.WebContent"),
        ],
        processScope: "OneView root plus presentation-engine processes absent from the clean prelaunch baseline"
    )).write(to: processCohort, options: .atomic)
    let ordinals = PresentationTraceFamilyCoverage.expectedBounceOrdinals(transitions: 20)
    try Data((ordinals.map { targetOrdinal in
        "\(targetOrdinal)|family-\(targetOrdinal)|family-\(targetOrdinal)"
    }.joined(separator: "\n") + "\n").utf8)
        .write(to: familyAcknowledgements, options: .atomic)
    try writeIdleCPUFixture([0.2, 0.1], to: svgCPU)
    try writeIdleCPUFixture([0.3, 0.2], to: videoCPU)
    return SelfTestFixtures(
        points: points,
        hitches: hitches,
        hangs: hangs,
        boundaryRSS: boundaryRSS,
        continuousRSS: continuousRSS,
        processCohort: processCohort,
        familyAcknowledgements: familyAcknowledgements,
        svgCPU: svgCPU,
        videoCPU: videoCPU,
        corpus: corpus
    )
}

private func writeResidentSamples(
    _ samples: [PresentationTraceResidentSample],
    to url: URL
) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let lines = try samples.map { try String(decoding: encoder.encode($0), as: UTF8.self) }
    try Data((lines.joined(separator: "\n") + "\n").utf8).write(
        to: url,
        options: .atomic
    )
}

private func writeIdleCPUFixture(_ samples: [Double], to url: URL) throws {
    let receipt = IdleCPUProcessReceipt(
        rootProcessID: 42,
        bundleIdentifier: "com.oneview.viewer",
        baselineEngineProcessIDs: [7, 11],
        sampleIntervalMilliseconds: 250,
        processScope: "fixture application and WebKit processes",
        samplesCorePercent: samples
    )
    try JSONEncoder().encode(receipt).write(to: url, options: .atomic)
}

func expectFailure(_ message: String, operation: () throws -> Void) throws {
    do {
        try operation()
    } catch {
        return
    }
    throw TraceAnalysisError.selfTest(message)
}

func traceRow(
    time: UInt64,
    event: String,
    identifier: String,
    name: String
) -> String {
    """
    <row>
      <event-time>\(time)</event-time>
      <event-type fmt="\(event)">\(event)</event-type>
      <os-signpost-identifier>\(identifier)</os-signpost-identifier>
      <signpost-name fmt="\(name)">\(name)</signpost-name>
    </row>
    """
}

func runCommand() throws {
    let arguments = CommandLine.arguments
    if arguments.count == 2, arguments[1] == "--self-test" {
        try runSelfTest()
        print("Presentation trace analyzer self-test passed")
        return
    }

    guard arguments.count == 17,
          let transitions = Int(arguments[13]),
          let sampleIntervalMilliseconds = UInt32(arguments[14])
    else {
        throw TraceAnalysisError.invalidArguments
    }
    let budgetURL = URL(fileURLWithPath: arguments[10])
    let currentCommit = try repositoryCommit(from: budgetURL.deletingLastPathComponent())
    let receipt = try PresentationTraceAnalyzer().analyze(
        pointsOfInterestURL: URL(fileURLWithPath: arguments[1]),
        hitchesURL: URL(fileURLWithPath: arguments[2]),
        hangsURL: URL(fileURLWithPath: arguments[3]),
        boundaryRSSURL: URL(fileURLWithPath: arguments[4]),
        continuousRSSURL: URL(fileURLWithPath: arguments[5]),
        processCohortURL: URL(fileURLWithPath: arguments[6]),
        familyAcknowledgementsURL: URL(fileURLWithPath: arguments[7]),
        svgCPUURL: URL(fileURLWithPath: arguments[8]),
        videoCPUURL: URL(fileURLWithPath: arguments[9]),
        budgetURL: budgetURL,
        corpusDirectory: URL(fileURLWithPath: arguments[11], isDirectory: true),
        requestedTransitions: transitions,
        continuousSampleIntervalMilliseconds: sampleIntervalMilliseconds,
        reportedCommit: arguments[15],
        currentCommit: currentCommit,
        instrumentsVersion: arguments[16]
    )
    let outputURL = URL(fileURLWithPath: arguments[12])
    try write(receipt, to: outputURL)
    print(
        "OneView presentation trace: \(receipt.committedTransitions) commits, "
            + "\(receipt.hitchCount) hitches, \(receipt.potentialHangCount) potential hangs"
    )
    print(
        "Paused CPU p95: SVG \(receipt.pausedSVGCPU.p95CorePercent)%, "
            + "video \(receipt.pausedVideoCPU.p95CorePercent)%"
    )
    print("Receipt: \(outputURL.path)")
}

do {
    try runCommand()
} catch {
    let message = "Presentation trace failed: \(error.localizedDescription)\n"
    FileHandle.standardError.write(Data(message.utf8))
    exit(1)
}
