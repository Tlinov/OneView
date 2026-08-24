import Darwin
import Foundation

func runContinuousResidentMeasurement(arguments: [String]) throws {
    guard arguments.count == 10,
          let rootPID = pid_t(arguments[2]),
          let intervalMilliseconds = UInt32(arguments[6]),
          (10 ... 20).contains(intervalMilliseconds)
    else { throw PresentationProcessSamplerError.invalidArguments }
    try establishContinuousSamplingPriority()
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
    waitForSamplingStartOrStop(startPath: arguments[7], stopPath: arguments[8])
    let intervalNanoseconds = UInt64(intervalMilliseconds) * 1_000_000
    var nextSample = DispatchTime.now().uptimeNanoseconds
    let sampleBuffer = ResidentSampleBuffer()
    let writerGroup = startResidentSampleWriter(
        buffer: sampleBuffer,
        outputPath: arguments[5]
    )
    let discoveryGroup = startProcessDiscovery(
        sampler: sampler,
        stopPath: arguments[8]
    )
    while access(arguments[8], F_OK) != 0 {
        try sampler.checkDiscoveryFailure()
        try sampleBuffer.checkWriteFailure()
        try sampleBuffer.append(sampler.sample())
        nextSample += intervalNanoseconds
        let now = DispatchTime.now().uptimeNanoseconds
        if nextSample > now {
            usleep(useconds_t((nextSample - now) / 1000))
        } else {
            nextSample = now
        }
    }
    sampleBuffer.finish()
    writerGroup.wait()
    discoveryGroup.wait()
    try sampleBuffer.checkWriteFailure()
    try sampler.checkDiscoveryFailure()
    try writeJSON(sampler.cohort, to: arguments[4])
}

func establishContinuousSamplingPriority() throws {
    guard setpriority(PRIO_DARWIN_PROCESS, 0, 0) == 0,
          setpriority(PRIO_DARWIN_THREAD, 0, 0) == 0,
          getpriority(PRIO_DARWIN_PROCESS, 0) == 0,
          getpriority(PRIO_DARWIN_THREAD, 0) == 0
    else { throw PresentationProcessSamplerError.schedulingPolicy }
}

private func waitForSamplingStartOrStop(startPath: String, stopPath: String) {
    while true {
        let didStart = FileManager.default.fileExists(atPath: startPath)
        let didStop = FileManager.default.fileExists(atPath: stopPath)
        if didStart || didStop {
            return
        }
        usleep(1000)
    }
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
