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
    let rootResidentBytes: UInt64
    let candidateEngineResidentBytes: UInt64
    let processIDs: [Int32]

    func validate(processCohort: PresentationTraceProcessCohort) throws {
        let cohortProcessIDs = Set(processCohort.processes.map(\.processID))
        guard uptimeNanoseconds > 0,
              rootResidentBytes > 0, rootResidentBytes <= residentBytes,
              candidateEngineResidentBytes == residentBytes - rootResidentBytes,
              processIDs.count > 1 || candidateEngineResidentBytes == 0,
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
            return Double($1.uptimeNanoseconds - $0.uptimeNanoseconds) / 1_000_000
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
              == "OneView root plus unverified presentation-engine candidates absent from the clean prelaunch baseline",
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
    let rootCorePercent: [Double]
    let candidateEngineCorePercent: [Double]
    let candidateEngineProcessIDs: [[Int32]]
    let p95CorePercent: Double

    private func validContributions(at index: Int) -> Bool {
        let ids = candidateEngineProcessIDs[index]
        let root = rootCorePercent[index]
        let extra = candidateEngineCorePercent[index]
        return root >= 0 && extra >= 0 && root + extra == samplesCorePercent[index]
            && ids == Array(Set(ids)).sorted() && ids.allSatisfy { $0 > 0 && $0 != rootProcessID }
            && Set(ids).isDisjoint(with: baselineEngineProcessIDs)
            && (!ids.isEmpty || extra == 0)
    }

    init(_ receipt: IdleCPUProcessReceipt) {
        rootProcessID = receipt.rootProcessID
        bundleIdentifier = receipt.bundleIdentifier
        baselineEngineProcessIDs = receipt.baselineEngineProcessIDs
        sampleIntervalMilliseconds = receipt.sampleIntervalMilliseconds
        processScope = receipt.processScope
        samplesCorePercent = receipt.samplesCorePercent
        rootCorePercent = receipt.rootCorePercent
        candidateEngineCorePercent = receipt.candidateEngineCorePercent
        candidateEngineProcessIDs = receipt.candidateEngineProcessIDs
        p95CorePercent = Self.p95(samplesCorePercent)
    }

    func validate() throws {
        guard rootProcessID > 0,
              bundleIdentifier == "com.oneview.viewer",
              baselineEngineProcessIDs.allSatisfy({ $0 > 0 }),
              baselineEngineProcessIDs == Array(Set(baselineEngineProcessIDs)).sorted(),
              sampleIntervalMilliseconds > 0,
              processScope == "OneView root plus unverified presentation-engine candidates absent from the clean prelaunch baseline",
              !samplesCorePercent.isEmpty,
              rootCorePercent.count == samplesCorePercent.count,
              candidateEngineCorePercent.count == samplesCorePercent.count,
              candidateEngineProcessIDs.count == samplesCorePercent.count,
              samplesCorePercent.indices.allSatisfy(validContributions),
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
