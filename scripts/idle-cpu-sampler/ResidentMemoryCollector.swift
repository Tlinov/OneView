import Darwin
import Foundation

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
    let sampler = try ContinuousResidentSampler(
        rootPID: rootPID,
        baselineProcessIDs: baseline,
        cohort: initialCohort
    )
    try sampler.discoverProcesses()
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
    let discoveryGroup = startProcessDiscovery(
        sampler: sampler,
        stopPath: arguments[8]
    )
    var publishedCohort = sampler.cohort
    while !FileManager.default.fileExists(atPath: arguments[8]) {
        try sampler.checkDiscoveryFailure()
        try writer.append(sampler.sample())
        let currentCohort = sampler.cohort
        if currentCohort != publishedCohort {
            try writeJSON(currentCohort, to: arguments[4])
            publishedCohort = currentCohort
        }
        nextSample += intervalNanoseconds
        let now = DispatchTime.now().uptimeNanoseconds
        if nextSample > now {
            usleep(useconds_t((nextSample - now) / 1000))
        } else {
            nextSample = now
        }
    }
    discoveryGroup.wait()
    try sampler.checkDiscoveryFailure()
    try writeJSON(sampler.cohort, to: arguments[4])
}

private func startProcessDiscovery(
    sampler: ContinuousResidentSampler,
    stopPath: String
) -> DispatchGroup {
    let group = DispatchGroup()
    group.enter()
    DispatchQueue(
        label: "oneview.presentation-process-discovery",
        qos: .utility
    ).async {
        defer { group.leave() }
        while access(stopPath, F_OK) != 0 {
            do {
                try sampler.discoverProcesses()
            } catch {
                sampler.recordDiscoveryFailure()
                return
            }
            usleep(20000)
        }
    }
    return group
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
