import Darwin
import Foundation

struct PresentationEngineProcess: Codable, Equatable {
    let processID: Int32
    let command: String
}

struct PresentationProcessCohortReceipt: Codable, Equatable {
    let rootProcessID: Int32
    let baselineEngineProcessIDs: [Int32]
    let processes: [PresentationEngineProcess]
    let processScope: String
}

struct PresentationResidentSample: Codable, Equatable {
    let uptimeNanoseconds: UInt64
    let residentBytes: UInt64
    let processIDs: [Int32]
}

struct PresentationProcessRow {
    let processID: pid_t
    let residentBytes: UInt64
    let command: String
}

enum PresentationProcessTable {
    static func processIDs() throws -> [pid_t] {
        let requiredCount = proc_listallpids(nil, 0)
        guard requiredCount > 0 else { throw PresentationProcessSamplerError.processList }
        var processIDs = [pid_t](repeating: 0, count: Int(requiredCount) + 64)
        let byteCount = Int32(processIDs.count * MemoryLayout<pid_t>.stride)
        let populatedCount = processIDs.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, byteCount)
        }
        guard populatedCount > 0 else { throw PresentationProcessSamplerError.processList }
        return processIDs.prefix(Int(populatedCount)).filter { $0 > 0 }
    }

    static func rows() throws -> [PresentationProcessRow] {
        try processIDs().compactMap { processID in
            guard let residentBytes = residentBytes(of: processID),
                  let command = command(of: processID)
            else { return nil }
            return PresentationProcessRow(
                processID: processID,
                residentBytes: residentBytes,
                command: command
            )
        }
    }

    static func residentBytes(of processID: pid_t) -> UInt64? {
        var taskInfo = proc_taskinfo()
        let taskInfoSize = Int32(MemoryLayout<proc_taskinfo>.stride)
        let result = withUnsafeMutablePointer(to: &taskInfo) { pointer in
            proc_pidinfo(processID, PROC_PIDTASKINFO, 0, pointer, taskInfoSize)
        }
        return result == taskInfoSize ? taskInfo.pti_resident_size : nil
    }

    static func command(of processID: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = path.withUnsafeMutableBytes { buffer in
            proc_pidpath(processID, buffer.baseAddress, UInt32(buffer.count))
        }
        return length > 0 ? String(cString: path) : nil
    }

    static func isPresentationEngine(_ command: String) -> Bool {
        [
            "WebKit",
            "VTDecoder",
            "VideoToolbox",
            "MediaToolbox",
            "CoreMedia",
            "QuickLook",
            "quicklook",
        ].contains { command.localizedCaseInsensitiveContains($0) }
    }
}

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

struct ContinuousResidentSampler {
    let rootPID: pid_t
    let baselineProcessIDs: Set<pid_t>
    private(set) var cohort: PresentationProcessCohortReceipt

    private var activeProcesses: [pid_t: PresentationEngineProcess]
    private var rejectedProcessIDs: Set<pid_t>

    init(
        rootPID: pid_t,
        baselineProcessIDs: Set<pid_t>,
        cohort: PresentationProcessCohortReceipt
    ) throws {
        guard cohort.rootProcessID == rootPID,
              cohort.baselineEngineProcessIDs == baselineProcessIDs.sorted(),
              cohort.processes.contains(where: { $0.processID == rootPID })
        else { throw PresentationProcessSamplerError.invalidCohort }
        self.rootPID = rootPID
        self.baselineProcessIDs = baselineProcessIDs
        self.cohort = cohort
        activeProcesses = Dictionary(
            uniqueKeysWithValues: cohort.processes.map { ($0.processID, $0) }
        )
        rejectedProcessIDs = []
        try discoverProcesses()
    }

    mutating func sample() throws -> PresentationResidentSample {
        try discoverProcesses()
        var residentBytes: UInt64 = 0
        var sampledProcessIDs: [pid_t] = []
        for processID in activeProcesses.keys.sorted() {
            guard let bytes = PresentationProcessTable.residentBytes(of: processID) else {
                activeProcesses.removeValue(forKey: processID)
                continue
            }
            residentBytes += bytes
            sampledProcessIDs.append(processID)
        }
        guard sampledProcessIDs.contains(rootPID) else {
            throw PresentationProcessSamplerError.processExited
        }
        return PresentationResidentSample(
            uptimeNanoseconds: DispatchTime.now().uptimeNanoseconds,
            residentBytes: residentBytes,
            processIDs: sampledProcessIDs
        )
    }

    private mutating func discoverProcesses() throws {
        let currentProcessIDs = try Set(PresentationProcessTable.processIDs())
        activeProcesses = activeProcesses.filter { currentProcessIDs.contains($0.key) }
        rejectedProcessIDs.formIntersection(currentProcessIDs)
        let candidates = currentProcessIDs.subtracting(baselineProcessIDs)
            .subtracting(activeProcesses.keys)
            .subtracting(rejectedProcessIDs)
            .subtracting([getpid()])
        var knownProcesses = Dictionary(
            uniqueKeysWithValues: cohort.processes.map { ($0.processID, $0) }
        )
        var cohortChanged = false
        for processID in candidates.sorted() {
            guard let command = PresentationProcessTable.command(of: processID) else { continue }
            let isTarget = processID == rootPID
                || PresentationProcessTable.isPresentationEngine(command)
            guard isTarget else {
                rejectedProcessIDs.insert(processID)
                continue
            }
            let process = PresentationEngineProcess(
                processID: processID,
                command: command
            )
            activeProcesses[processID] = process
            if knownProcesses[processID] != process {
                knownProcesses[processID] = process
                cohortChanged = true
            }
        }
        if cohortChanged {
            cohort = PresentationProcessCohortReceipt(
                rootProcessID: cohort.rootProcessID,
                baselineEngineProcessIDs: cohort.baselineEngineProcessIDs,
                processes: knownProcesses.values.sorted { $0.processID < $1.processID },
                processScope: cohort.processScope
            )
        }
    }
}

func appendSample(_ sample: PresentationResidentSample, to outputPath: String) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    var payload = try encoder.encode(sample)
    payload.append(0x0A)
    let handle = FileHandle(forWritingAtPath: outputPath) ?? {
        FileManager.default.createFile(atPath: outputPath, contents: nil)
        return FileHandle(forWritingAtPath: outputPath)
    }()
    guard let handle else { throw PresentationProcessSamplerError.invalidArguments }
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: payload)
}

func residentSamples(at path: String) throws -> [PresentationResidentSample] {
    let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
    guard !data.isEmpty else { return [] }
    let completeData: Data
    if data.last == 0x0A {
        completeData = data
    } else if let lastNewline = data.lastIndex(of: 0x0A) {
        completeData = Data(data[...lastNewline])
    } else {
        return []
    }
    return try String(decoding: completeData, as: UTF8.self)
        .split(whereSeparator: \.isNewline)
        .map { line in
            try JSONDecoder().decode(
                PresentationResidentSample.self,
                from: Data(line.utf8)
            )
        }
}

func runContinuousResidentMeasurement(arguments: [String]) throws {
    guard arguments.count == 10,
          let rootPID = pid_t(arguments[2]),
          let intervalMilliseconds = UInt32(arguments[6]),
          (10 ... 20).contains(intervalMilliseconds)
    else { throw PresentationProcessSamplerError.invalidArguments }
    let baseline = try baselineProcessIDs(at: arguments[3])
    let initialCohort = try JSONDecoder().decode(
        PresentationProcessCohortReceipt.self,
        from: Data(contentsOf: URL(fileURLWithPath: arguments[4]), options: .mappedIfSafe)
    )
    var sampler = try ContinuousResidentSampler(
        rootPID: rootPID,
        baselineProcessIDs: baseline,
        cohort: initialCohort
    )
    try writeJSON(sampler.cohort, to: arguments[4])
    try Data("ready\n".utf8).write(
        to: URL(fileURLWithPath: arguments[9]),
        options: .atomic
    )
    while !FileManager.default.fileExists(atPath: arguments[7]),
          !FileManager.default.fileExists(atPath: arguments[8])
    {
        usleep(1000)
    }
    let intervalNanoseconds = UInt64(intervalMilliseconds) * 1_000_000
    var nextSample = DispatchTime.now().uptimeNanoseconds
    while !FileManager.default.fileExists(atPath: arguments[8]) {
        let previousCohort = sampler.cohort
        try appendSample(sampler.sample(), to: arguments[5])
        if sampler.cohort != previousCohort {
            try writeJSON(sampler.cohort, to: arguments[4])
        }
        nextSample += intervalNanoseconds
        let now = DispatchTime.now().uptimeNanoseconds
        if nextSample > now {
            usleep(useconds_t((nextSample - now) / 1000))
        } else {
            nextSample = now
        }
    }
}

func appendNextResidentSample(arguments: [String]) throws {
    guard arguments.count == 5,
          let timeoutMilliseconds = UInt64(arguments[4]),
          timeoutMilliseconds > 0
    else { throw PresentationProcessSamplerError.invalidArguments }
    let minimumUptime = DispatchTime.now().uptimeNanoseconds
    let deadline = minimumUptime + timeoutMilliseconds * 1_000_000
    while DispatchTime.now().uptimeNanoseconds < deadline {
        if let sample = try residentSamples(at: arguments[2]).first(where: {
            $0.uptimeNanoseconds >= minimumUptime
        }) {
            try appendSample(sample, to: arguments[3])
            return
        }
        usleep(1000)
    }
    throw PresentationProcessSamplerError.invalidArguments
}

func runIdleMeasurement(arguments: [String]) throws {
    guard arguments.count == 7,
          let pid = pid_t(arguments[1]),
          let samples = Int(arguments[4]),
          let intervalMilliseconds = UInt32(arguments[5]),
          samples > 0,
          intervalMilliseconds > 0
    else { throw PresentationProcessSamplerError.invalidArguments }
    let baseline = try baselineProcessIDs(at: arguments[3])
    let values = try IdleCPUSampler(
        rootPID: pid,
        baselineEngineProcessIDs: baseline,
        sampleCount: samples,
        intervalMicroseconds: intervalMilliseconds * 1000
    ).run()
    try writeJSON(IdleCPUProcessReceipt(
        rootProcessID: pid,
        bundleIdentifier: arguments[2],
        baselineEngineProcessIDs: baseline.sorted(),
        sampleIntervalMilliseconds: intervalMilliseconds,
        processScope: "application process plus presentation-engine processes launched after its clean baseline",
        samplesCorePercent: values.map { ($0 * 10000).rounded() / 10000 }
    ), to: arguments[6])
}

func runSelfTest() throws {
    precondition(PresentationProcessTable.isPresentationEngine("com.apple.WebKit.WebContent"))
    precondition(PresentationProcessTable.isPresentationEngine("QuickLookUIService"))
    precondition(!PresentationProcessTable.isPresentationEngine("OneView"))
    let receipt = PresentationProcessCohortReceipt(
        rootProcessID: 42,
        baselineEngineProcessIDs: [7],
        processes: [
            PresentationEngineProcess(processID: 42, command: "OneView"),
            PresentationEngineProcess(processID: 43, command: "com.apple.WebKit.WebContent"),
        ],
        processScope: "fixture"
    )
    let data = try JSONEncoder().encode(receipt)
    let decoded = try JSONDecoder().decode(
        PresentationProcessCohortReceipt.self,
        from: data
    )
    precondition(decoded == receipt)
    let sample = PresentationResidentSample(
        uptimeNanoseconds: 123,
        residentBytes: 456,
        processIDs: [42, 43]
    )
    let encodedSample = try JSONEncoder().encode(sample)
    let decodedSample = try JSONDecoder().decode(
        PresentationResidentSample.self,
        from: encodedSample
    )
    precondition(decodedSample == sample)
    let sampleFile = FileManager.default.temporaryDirectory
        .appendingPathComponent("oneview-resident-samples-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: sampleFile) }
    try appendSample(sample, to: sampleFile.path)
    try appendSample(PresentationResidentSample(
        uptimeNanoseconds: 124,
        residentBytes: 500,
        processIDs: [42]
    ), to: sampleFile.path)
    let roundTrippedSamples = try residentSamples(at: sampleFile.path)
    precondition(roundTrippedSamples.map(\.residentBytes) == [456, 500])
    print("Presentation process sampler self-test passed")
}

func run() throws {
    let arguments = CommandLine.arguments
    if arguments.count == 2, arguments[1] == "--self-test" {
        try runSelfTest()
        return
    }
    if arguments.count == 3, arguments[1] == "--write-baseline" {
        try writeBaseline(to: arguments[2])
        return
    }
    if arguments.count == 5, arguments[1] == "--capture-cohort",
       let rootPID = pid_t(arguments[2])
    {
        try captureCohort(
            rootPID: rootPID,
            baselinePath: arguments[3],
            outputPath: arguments[4]
        )
        return
    }
    if arguments.count == 5, arguments[1] == "--append-next-rss" {
        try appendNextResidentSample(arguments: arguments)
        return
    }
    if arguments.count == 10, arguments[1] == "--continuous-rss" {
        try runContinuousResidentMeasurement(arguments: arguments)
        return
    }
    try runIdleMeasurement(arguments: arguments)
}

do {
    try run()
} catch {
    FileHandle.standardError.write(Data(
        "Presentation process sampling failed: \(error.localizedDescription)\n".utf8
    ))
    exit(1)
}
