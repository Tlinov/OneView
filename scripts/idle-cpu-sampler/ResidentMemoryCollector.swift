import Darwin
import Foundation

func runContinuousResidentMeasurement(arguments: [String]) throws {
    guard arguments.count == 13,
          let boundaries = Int(arguments[12]), boundaries > 0,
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
    let samplingTimer = try CriticalSamplingTimer(
        intervalMilliseconds: intervalMilliseconds
    )
    let sampleBuffer = ResidentSampleBuffer()
    let writerGroup = startResidentSampleWriter(
        buffer: sampleBuffer,
        outputPath: arguments[5],
        boundaryMarksPath: arguments[10],
        boundaryOutputPath: arguments[11],
        expectedCount: boundaries
    )
    let discoveryGroup = startProcessDiscovery(
        sampler: sampler,
        stopPath: arguments[8]
    )
    while access(arguments[8], F_OK) != 0 {
        try sampler.checkDiscoveryFailure()
        try sampleBuffer.checkWriteFailure()
        try sampleBuffer.append(sampler.sample())
        try samplingTimer.waitForNextTick()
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
