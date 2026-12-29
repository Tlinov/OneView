import Darwin
import Foundation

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
        processScope: "OneView root plus unverified presentation-engine candidates absent from the clean prelaunch baseline",
        samplesCorePercent: values.map(\.totalCorePercent),
        rootCorePercent: values.map(\.rootCorePercent),
        candidateEngineCorePercent: values.map(\.candidateEngineCorePercent),
        candidateEngineProcessIDs: values.map(\.candidateEngineProcessIDs)
    ), to: arguments[6])
}

func runSelfTest() throws {
    try verifyContinuousSamplingOwnsItsSchedulingPolicy()
    try verifyCriticalSamplingClockCadence()
    try verifyCPUTimeUnits()
    precondition(PresentationProcessTable.isPresentationEngine("com.apple.WebKit.WebContent"))
    precondition(PresentationProcessTable.isPresentationEngine("QuickLookUIService"))
    precondition(!PresentationProcessTable.isPresentationEngine("OneView"))
    precondition((PresentationProcessTable.residentBytes(of: getpid()) ?? 0) > 0)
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
        rootResidentBytes: 400,
        candidateEngineResidentBytes: 56,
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
    let writer = try ResidentSampleWriter(outputPath: sampleFile.path)
    try writer.append(sample)
    try writer.append(PresentationResidentSample(
        uptimeNanoseconds: 124,
        residentBytes: 500,
        rootResidentBytes: 500,
        candidateEngineResidentBytes: 0,
        processIDs: [42]
    ))
    try writer.close()
    let roundTrippedSamples = try Data(contentsOf: sampleFile).split(separator: 0x0A).map {
        try JSONDecoder().decode(PresentationResidentSample.self, from: Data($0))
    }
    precondition(roundTrippedSamples.map(\.residentBytes) == [456, 500])
    let boundaries = try residentBoundaries(in: roundTrippedSamples, marks: "120\n124\n", expectedCount: 2)
    precondition(boundaries == roundTrippedSamples)
    for invalid in ["120\n121\n", "124\n123\n", "120\n124", "120\n", "120\n125\n"] {
        precondition((try? residentBoundaries(in: roundTrippedSamples, marks: invalid, expectedCount: 2)) == nil)
    }
    try verifyDiscoveryCannotDelayResidentSampling()
    verifyBlockedWriterCannotDelayResidentSampling(sample: sample)
    print("Presentation process sampler self-test passed")
}

private func verifyCPUTimeUnits() throws {
    func cpuMicroseconds() -> Double {
        var usage = rusage()
        precondition(getrusage(RUSAGE_SELF, &usage) == 0)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1_000_000
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec)
    }

    let sampler = IdleCPUSampler(
        rootPID: getpid(),
        baselineEngineProcessIDs: [],
        sampleCount: 1,
        intervalMicroseconds: 1
    )
    let cpuBefore = cpuMicroseconds()
    let uptimeBefore = mach_absolute_time()
    let reading = try sampler.reading()
    let uptimeAfter = mach_absolute_time()
    let cpuAfter = cpuMicroseconds()
    precondition((uptimeBefore ... uptimeAfter).contains(reading.uptimeTicks))

    guard let cpuTicks = reading.processTicks[getpid()] else { throw PresentationProcessSamplerError.processExited }
    var timebase = mach_timebase_info_data_t()
    precondition(mach_timebase_info(&timebase) == KERN_SUCCESS)
    let measured = Double(cpuTicks) * Double(timebase.numer) / Double(timebase.denom) / 1000
    // getrusage truncates user and system time to whole microseconds separately.
    precondition(measured >= cpuBefore && measured < cpuAfter + 2)
}

private func verifyCriticalSamplingClockCadence() throws {
    let intervalMilliseconds: UInt32 = 15
    precondition(CriticalSamplingTimer.schedulingFlags == UInt32(NOTE_CRITICAL))
    let timer = try CriticalSamplingTimer(
        intervalMilliseconds: intervalMilliseconds
    )
    let firstDeliveryCount = try timer.waitForNextTick()
    precondition(firstDeliveryCount >= 1)

    let delayedUntil = DispatchTime.now().uptimeNanoseconds
        + UInt64(intervalMilliseconds) * 5 * 1_000_000
    while DispatchTime.now().uptimeNanoseconds < delayedUntil {
        usleep(1000)
    }
    let delayedDeliveryCount = try timer.waitForNextTick()
    precondition(delayedDeliveryCount >= 4)
}

private func verifyContinuousSamplingOwnsItsSchedulingPolicy() throws {
    guard setpriority(PRIO_DARWIN_PROCESS, 0, PRIO_DARWIN_BG) == 0 else {
        throw PresentationProcessSamplerError.schedulingPolicy
    }
    precondition(getpriority(PRIO_DARWIN_PROCESS, 0) == 1)
    try establishContinuousSamplingPriority()
    precondition(getpriority(PRIO_DARWIN_PROCESS, 0) == 0)
    precondition(getpriority(PRIO_DARWIN_THREAD, 0) == 0)
}

private func verifyDiscoveryCannotDelayResidentSampling() throws {
    let discoveryStarted = DispatchSemaphore(value: 0)
    let releaseDiscovery = DispatchSemaphore(value: 0)
    let cohort = PresentationProcessCohortReceipt(
        rootProcessID: 42,
        baselineEngineProcessIDs: [],
        processes: [PresentationEngineProcess(processID: 42, command: "OneView")],
        processScope: "fixture"
    )
    let probe = PresentationProcessProbe(
        processIDs: {
            discoveryStarted.signal()
            releaseDiscovery.wait()
            return [42, 43]
        },
        residentBytes: { [42, 43].contains($0) ? 4096 : nil },
        command: {
            switch $0 {
            case 42: "OneView"
            case 43: "com.apple.WebKit.WebContent"
            default: nil
            }
        }
    )
    let sampler = try ContinuousResidentSampler(
        rootPID: 42,
        baselineProcessIDs: [],
        cohort: cohort,
        probe: probe
    )
    let discoveryFinished = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        try? sampler.discoverProcesses()
        discoveryFinished.signal()
    }
    precondition(discoveryStarted.wait(timeout: .now() + 1) == .success)
    let started = DispatchTime.now().uptimeNanoseconds
    let sampled = try sampler.sample()
    let elapsed = DispatchTime.now().uptimeNanoseconds - started
    precondition(sampled.residentBytes == 4096)
    precondition(elapsed < 50_000_000)
    releaseDiscovery.signal()
    precondition(discoveryFinished.wait(timeout: .now() + 1) == .success)
    let discoveredSample = try sampler.sample()
    precondition(discoveredSample.residentBytes == 8192)
    precondition(discoveredSample.rootResidentBytes == 4096)
    precondition(discoveredSample.candidateEngineResidentBytes == 4096)
    let cpu = try IdleCPUSampler.sample(rootPID: 42, start: [42: 10, 43: 0], end: [42: 11, 43: 2], elapsed: 100)
    precondition(cpu.rootCorePercent == 1 && cpu.candidateEngineCorePercent == 2)
    precondition(cpu.candidateEngineProcessIDs == [43] && cpu.totalCorePercent == 3)
    precondition(discoveredSample.processIDs == [42, 43])
    precondition(sampler.cohort.processes.map(\.processID) == [42, 43])
}

private func verifyBlockedWriterCannotDelayResidentSampling(
    sample: PresentationResidentSample
) {
    let buffer = ResidentSampleBuffer()
    let consumerStarted = DispatchSemaphore(value: 0)
    let releaseConsumer = DispatchSemaphore(value: 0)
    let consumerFinished = DispatchSemaphore(value: 0)
    buffer.append(sample)
    DispatchQueue.global().async {
        precondition(buffer.nextBatch()?.count == 1)
        consumerStarted.signal()
        releaseConsumer.wait()
        while buffer.nextBatch() != nil {}
        consumerFinished.signal()
    }
    precondition(consumerStarted.wait(timeout: .now() + 1) == .success)
    let started = DispatchTime.now().uptimeNanoseconds
    for offset in 1 ... 100 {
        buffer.append(PresentationResidentSample(
            uptimeNanoseconds: sample.uptimeNanoseconds + UInt64(offset),
            residentBytes: sample.residentBytes,
            rootResidentBytes: sample.rootResidentBytes,
            candidateEngineResidentBytes: sample.candidateEngineResidentBytes,
            processIDs: sample.processIDs
        ))
    }
    let elapsed = DispatchTime.now().uptimeNanoseconds - started
    precondition(elapsed < 50_000_000)
    buffer.finish()
    releaseConsumer.signal()
    precondition(consumerFinished.wait(timeout: .now() + 1) == .success)
}
