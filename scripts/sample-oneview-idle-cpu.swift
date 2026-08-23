import Darwin
import Foundation

struct IdleCPUSampler {
    let rootPID: pid_t
    let baselineEngineProcessIDs: Set<pid_t>
    let sampleCount: Int
    let intervalMicroseconds: useconds_t

    func run() throws -> [Double] {
        guard rootPID > 0, sampleCount > 0, intervalMicroseconds > 0 else {
            throw IdleCPUSamplerError.invalidArguments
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
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "pid=,comm="]
        process.standardOutput = output
        process.standardError = Pipe()
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw IdleCPUSamplerError.processList }
        let rows = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
        let pids = rows.compactMap { row -> pid_t? in
            let fields = row.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard let pid = fields.first.flatMap({ pid_t($0) }) else { return nil }
            if pid == rootPID { return pid }
            guard pid != getpid(),
                  !baselineEngineProcessIDs.contains(pid),
                  fields.count == 2,
                  Self.isPresentationEngine(String(fields[1]))
            else { return nil }
            return pid
        }
        var result: [pid_t: UInt64] = [:]
        for pid in Set(pids) {
            var info = rusage_info_v4()
            let status = withUnsafeMutablePointer(to: &info) { pointer in
                proc_pid_rusage(
                    pid,
                    RUSAGE_INFO_V4,
                    UnsafeMutableRawPointer(pointer)
                        .assumingMemoryBound(to: rusage_info_t?.self)
                )
            }
            if status == 0 {
                result[pid] = info.ri_user_time + info.ri_system_time
            }
        }
        guard result[rootPID] != nil else { throw IdleCPUSamplerError.processExited }
        return result
    }

    private static func isPresentationEngine(_ command: String) -> Bool {
        ["WebKit", "VTDecoder", "VideoToolbox", "MediaToolbox", "CoreMedia"].contains {
            command.localizedCaseInsensitiveContains($0)
        }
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

enum IdleCPUSamplerError: LocalizedError {
    case invalidArguments
    case processList
    case processExited

    var errorDescription: String? {
        switch self {
        case .invalidArguments:
            "usage: sample-oneview-idle-cpu.swift PID BUNDLE_IDENTIFIER BASELINE_ENGINE_PIDS SAMPLES INTERVAL_MS OUTPUT_JSON"
        case .processList:
            "Could not enumerate OneView and its presentation engine processes."
        case .processExited:
            "OneView exited during paused CPU measurement."
        }
    }
}

func run() throws {
    let arguments = CommandLine.arguments
    guard arguments.count == 7,
          let pid = pid_t(arguments[1]),
          let samples = Int(arguments[4]),
          let intervalMilliseconds = UInt32(arguments[5]),
          samples > 0,
          intervalMilliseconds > 0
    else { throw IdleCPUSamplerError.invalidArguments }
    let baselineEngineProcessIDs = try Set(
        String(contentsOfFile: arguments[3], encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .compactMap { pid_t($0.trimmingCharacters(in: .whitespaces)) }
    )
    let values = try IdleCPUSampler(
        rootPID: pid,
        baselineEngineProcessIDs: baselineEngineProcessIDs,
        sampleCount: samples,
        intervalMicroseconds: intervalMilliseconds * 1000
    ).run()
    let receipt = IdleCPUProcessReceipt(
        rootProcessID: pid,
        bundleIdentifier: arguments[2],
        baselineEngineProcessIDs: baselineEngineProcessIDs.sorted(),
        sampleIntervalMilliseconds: intervalMilliseconds,
        processScope: "application process plus presentation-engine processes launched after its clean baseline",
        samplesCorePercent: values.map { ($0 * 10000).rounded() / 10000 }
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(receipt).write(
        to: URL(fileURLWithPath: arguments[6]),
        options: .atomic
    )
}

do {
    try run()
} catch {
    FileHandle.standardError.write(Data("Idle CPU sampling failed: \(error.localizedDescription)\n".utf8))
    exit(1)
}
