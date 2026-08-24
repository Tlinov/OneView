import Darwin
import Foundation

struct IdleCPUSampler {
    let rootPID: pid_t
    let baselineEngineProcessIDs: Set<pid_t>
    let sampleCount: Int
    let intervalMicroseconds: useconds_t

    func run() throws -> [Double] {
        guard rootPID > 0, sampleCount > 0, intervalMicroseconds > 0 else {
            throw PresentationProcessSamplerError.invalidArguments
        }
        return try (0 ..< sampleCount).map { _ in try sample() }
    }

    private func sample() throws -> Double {
        let start = try processCPUTimes()
        let startedAt = DispatchTime.now().uptimeNanoseconds
        usleep(intervalMicroseconds)
        let elapsed = DispatchTime.now().uptimeNanoseconds - startedAt
        let end = try processCPUTimes()
        let commonPIDs = Set(start.keys).intersection(end.keys)
        let consumed = commonPIDs.reduce(UInt64(0)) { total, pid in
            let before = start[pid] ?? 0
            let after = end[pid] ?? before
            return total + (after > before ? after - before : 0)
        }
        return elapsed > 0 ? Double(consumed) / Double(elapsed) * 100 : 0
    }

    private func processCPUTimes() throws -> [pid_t: UInt64] {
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
        return result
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
    let processes = ([root] + engines)
        .map { PresentationEngineProcess(processID: $0.processID, command: $0.command) }
        .sorted { $0.processID < $1.processID }
    try writeJSON(PresentationProcessCohortReceipt(
        rootProcessID: rootPID,
        baselineEngineProcessIDs: baseline.sorted(),
        processes: processes,
        processScope: "OneView root plus presentation-engine processes absent from the clean prelaunch baseline"
    ), to: outputPath)
}
