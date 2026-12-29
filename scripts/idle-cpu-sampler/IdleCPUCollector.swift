import Darwin
import Foundation

struct IdleCPUSampler {
    let rootPID: pid_t
    let baselineEngineProcessIDs: Set<pid_t>
    let sampleCount: Int
    let intervalMicroseconds: useconds_t

    struct Sample {
        let rootCorePercent: Double
        let candidateEngineCorePercent: Double
        let candidateEngineProcessIDs: [pid_t]

        var totalCorePercent: Double {
            rootCorePercent + candidateEngineCorePercent
        }
    }

    func run() throws -> [Sample] {
        guard rootPID > 0, sampleCount > 0, intervalMicroseconds > 0 else {
            throw PresentationProcessSamplerError.invalidArguments
        }
        var start = try reading()
        return try (0 ..< sampleCount).map { _ in
            usleep(intervalMicroseconds)
            let end = try reading()
            defer { start = end }
            return try Self.sample(
                rootPID: rootPID,
                start: start.processTicks,
                end: end.processTicks,
                elapsed: end.uptimeTicks - start.uptimeTicks
            )
        }
    }

    static func sample(
        rootPID: pid_t,
        start: [pid_t: UInt64],
        end: [pid_t: UInt64],
        elapsed: UInt64
    ) throws -> Sample {
        let common = Set(start.keys).intersection(end.keys)
        guard elapsed > 0, common.contains(rootPID) else { throw PresentationProcessSamplerError.processExited }
        let candidates = common.subtracting([rootPID]).sorted()
        func consumed(_ pid: pid_t) -> UInt64 {
            let before = start[pid] ?? 0
            let after = end[pid] ?? before
            return after > before ? after - before : 0
        }
        let extra = candidates.reduce(UInt64(0)) { $0 + consumed($1) }
        return Sample(
            rootCorePercent: Double(consumed(rootPID)) / Double(elapsed) * 100,
            candidateEngineCorePercent: Double(extra) / Double(elapsed) * 100,
            candidateEngineProcessIDs: candidates
        )
    }

    func reading() throws -> (processTicks: [pid_t: UInt64], uptimeTicks: UInt64) {
        let rows = try PresentationProcessTable.rows()
        let pids = rows.compactMap { row -> pid_t? in
            if row.processID == rootPID { return row.processID }
            guard row.processID != getpid(),
                  !baselineEngineProcessIDs.contains(row.processID),
                  PresentationProcessTable.isPresentationEngine(row.command)
            else { return nil }
            return row.processID
        }
        var result: [pid_t: UInt64] = [:]
        for pid in Set(pids) {
            if let info = PresentationProcessTable.resourceUsage(of: pid) {
                result[pid] = info.ri_user_time + info.ri_system_time
            }
        }
        guard result[rootPID] != nil else {
            throw PresentationProcessSamplerError.processExited
        }
        // proc_pid_rusage reports user and system time in Mach ticks. Keep the denominator in the same units.
        return (result, mach_absolute_time())
    }
}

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

enum PresentationProcessSamplerError: LocalizedError {
    case invalidArguments
    case invalidCohort
    case processList
    case processExited
    case samplingClock
    case schedulingPolicy

    var errorDescription: String? {
        switch self {
        case .invalidArguments:
            "Invalid presentation process sampler arguments."
        case .invalidCohort:
            "The warmed presentation process cohort is incomplete."
        case .processList:
            "Could not enumerate OneView and its presentation engine processes."
        case .processExited:
            "OneView exited during presentation process measurement."
        case .samplingClock:
            "The presentation sampler could not establish its critical interval clock."
        case .schedulingPolicy:
            "The presentation sampler could not establish its foreground scheduling policy."
        }
    }
}

func baselineProcessIDs(at path: String) throws -> Set<pid_t> {
    try Set(
        String(contentsOfFile: path, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .compactMap { pid_t($0.trimmingCharacters(in: .whitespaces)) }
    )
}

func writeJSON(_ value: some Encodable, to path: String) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(value).write(
        to: URL(fileURLWithPath: path),
        options: .atomic
    )
}

func writeBaseline(to path: String) throws {
    let processIDs = try PresentationProcessTable.rows()
        .filter { PresentationProcessTable.isPresentationEngine($0.command) }
        .map(\.processID)
        .sorted()
    try Data((processIDs.map(String.init).joined(separator: "\n") + "\n").utf8)
        .write(to: URL(fileURLWithPath: path), options: .atomic)
}

func captureCohort(rootPID: pid_t, baselinePath: String, outputPath: String) throws {
    let baseline = try baselineProcessIDs(at: baselinePath)
    let rows = try PresentationProcessTable.rows()
    guard let root = rows.first(where: { $0.processID == rootPID }) else {
        throw PresentationProcessSamplerError.processExited
    }
    let engines = rows.filter {
        $0.processID != rootPID
            && !baseline.contains($0.processID)
            && PresentationProcessTable.isPresentationEngine($0.command)
    }
    let processes = ([root] + engines).sorted { $0.processID < $1.processID }
    try writeJSON(PresentationProcessCohortReceipt(
        rootProcessID: rootPID,
        baselineEngineProcessIDs: baseline.sorted(),
        processes: processes,
        processScope: "OneView root plus unverified presentation-engine candidates absent from the clean prelaunch baseline"
    ), to: outputPath)
}
