import Darwin
import Foundation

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

final class ResidentSampleWriter {
    private let encoder: JSONEncoder
    private let handle: FileHandle

    init(outputPath: String) throws {
        encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let handle = FileHandle(forWritingAtPath: outputPath) ?? {
            FileManager.default.createFile(atPath: outputPath, contents: nil)
            return FileHandle(forWritingAtPath: outputPath)
        }()
        guard let handle else { throw PresentationProcessSamplerError.invalidArguments }
        self.handle = handle
        try handle.seekToEnd()
    }

    func append(_ sample: PresentationResidentSample) throws {
        var payload = try encoder.encode(sample)
        payload.append(0x0A)
        try handle.write(contentsOf: payload)
    }

    func close() throws {
        try handle.close()
    }
}

func appendSample(_ sample: PresentationResidentSample, to outputPath: String) throws {
    let writer = try ResidentSampleWriter(outputPath: outputPath)
    defer { try? writer.close() }
    try writer.append(sample)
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
    let writer = try ResidentSampleWriter(outputPath: arguments[5])
    defer { try? writer.close() }
    while !FileManager.default.fileExists(atPath: arguments[8]) {
        let previousCohort = sampler.cohort
        try writer.append(sampler.sample())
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
