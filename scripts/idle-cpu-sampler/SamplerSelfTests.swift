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
    let writer = try ResidentSampleWriter(outputPath: sampleFile.path)
    try writer.append(sample)
    try writer.append(PresentationResidentSample(
        uptimeNanoseconds: 124,
        residentBytes: 500,
        processIDs: [42]
    ))
    try writer.close()
    let roundTrippedSamples = try residentSamples(at: sampleFile.path)
    precondition(roundTrippedSamples.map(\.residentBytes) == [456, 500])
    print("Presentation process sampler self-test passed")
}
