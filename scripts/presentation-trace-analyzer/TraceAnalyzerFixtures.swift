import CryptoKit
import Darwin
import Foundation

struct SelfTestFixtures {
    let points: URL
    let hitches: URL
    let hangs: URL
    let boundaryRSS: URL
    let continuousRSS: URL
    let processCohort: URL
    let familyAcknowledgements: URL
    let svgCPU: URL
    let videoCPU: URL
    let corpus: URL
}

func makeSelfTestFixtures(in directory: URL) throws -> SelfTestFixtures {
    var rows = ""
    var nanoseconds: UInt64 = 1_000_000
    for index in 0 ..< 20 {
        rows += traceRow(
            time: nanoseconds,
            event: "Begin",
            identifier: "commit-\(index)",
            name: "CommitPresentation"
        )
        nanoseconds += 500_000
        rows += traceRow(
            time: nanoseconds,
            event: "End",
            identifier: "commit-\(index)",
            name: "CommitPresentation"
        )
        rows += traceRow(
            time: nanoseconds,
            event: "Begin",
            identifier: "display-\(index)",
            name: "StateToDisplayPresentation"
        )
        nanoseconds += 1_000_000
        rows += traceRow(
            time: nanoseconds,
            event: "End",
            identifier: "display-\(index)",
            name: "StateToDisplayPresentation"
        )
        rows += traceRow(
            time: nanoseconds,
            event: "Begin",
            identifier: "make-surface-\(index)",
            name: "MakePresentationSurface"
        )
        nanoseconds += 300_000
        rows += traceRow(
            time: nanoseconds,
            event: "End",
            identifier: "make-surface-\(index)",
            name: "MakePresentationSurface"
        )
        rows += traceRow(
            time: nanoseconds,
            event: "Begin",
            identifier: "mount-\(index)",
            name: "MountPresentation"
        )
        nanoseconds += 400_000
        rows += traceRow(
            time: nanoseconds,
            event: "End",
            identifier: "mount-\(index)",
            name: "MountPresentation"
        )
        nanoseconds += 1_000_000
    }
    for index in 0 ..< 2 {
        rows += traceRow(
            time: nanoseconds,
            event: "Begin",
            identifier: "update-\(index)",
            name: "UpdatePresentation"
        )
        nanoseconds += 250_000
        rows += traceRow(
            time: nanoseconds,
            event: "End",
            identifier: "update-\(index)",
            name: "UpdatePresentation"
        )
    }
    let points = directory.appendingPathComponent("points.xml")
    let hitches = directory.appendingPathComponent("hitches.xml")
    let hangs = directory.appendingPathComponent("hangs.xml")
    let boundaryRSS = directory.appendingPathComponent("rss-boundaries.jsonl")
    let continuousRSS = directory.appendingPathComponent("rss-continuous.jsonl")
    let processCohort = directory.appendingPathComponent("process-cohort.json")
    let familyAcknowledgements = directory.appendingPathComponent("families.txt")
    let svgCPU = directory.appendingPathComponent("svg-cpu.json")
    let videoCPU = directory.appendingPathComponent("video-cpu.json")
    let corpus = directory.appendingPathComponent("Corpus", isDirectory: true)
    try FileManager.default.createDirectory(at: corpus, withIntermediateDirectories: true)
    try Data("fixture".utf8).write(to: corpus.appendingPathComponent("fixture.txt"))
    try Data("<trace-query-result><node>\(rows)</node></trace-query-result>".utf8)
        .write(to: points)
    try Data("<trace-query-result><node/></trace-query-result>".utf8).write(to: hitches)
    try Data("<trace-query-result><node/></trace-query-result>".utf8).write(to: hangs)
    let continuousSamples = (0 ... 60).map { index in
        PresentationTraceResidentSample(
            uptimeNanoseconds: 1_000_000_000 + UInt64(index) * 15_000_000,
            residentBytes: index.isMultiple(of: 7)
                ? 102_000_000
                : (index.isMultiple(of: 3) ? 100_000_000 : 101_000_000),
            processIDs: [42, 43]
        )
    }
    let boundarySamples = stride(from: 0, through: 60, by: 3).map {
        continuousSamples[$0]
    }
    try writeResidentSamples(boundarySamples, to: boundaryRSS)
    try writeResidentSamples(continuousSamples, to: continuousRSS)
    try JSONEncoder().encode(PresentationTraceProcessCohort(
        rootProcessID: 42,
        baselineEngineProcessIDs: [7, 11],
        processes: [
            PresentationTraceProcess(processID: 42, command: "/Applications/OneView.app/Contents/MacOS/OneView"),
            PresentationTraceProcess(processID: 43, command: "com.apple.WebKit.WebContent"),
        ],
        processScope: "OneView root plus presentation-engine processes absent from the clean prelaunch baseline"
    )).write(to: processCohort, options: .atomic)
    let ordinals = PresentationTraceFamilyCoverage.expectedBounceOrdinals(transitions: 20)
    try Data((ordinals.map { targetOrdinal in
        "\(targetOrdinal)|family-\(targetOrdinal)|family-\(targetOrdinal)"
    }.joined(separator: "\n") + "\n").utf8)
        .write(to: familyAcknowledgements, options: .atomic)
    try writeIdleCPUFixture([0.2, 0.1], to: svgCPU)
    try writeIdleCPUFixture([0.3, 0.2], to: videoCPU)
    return SelfTestFixtures(
        points: points,
        hitches: hitches,
        hangs: hangs,
        boundaryRSS: boundaryRSS,
        continuousRSS: continuousRSS,
        processCohort: processCohort,
        familyAcknowledgements: familyAcknowledgements,
        svgCPU: svgCPU,
        videoCPU: videoCPU,
        corpus: corpus
    )
}

private func writeResidentSamples(
    _ samples: [PresentationTraceResidentSample],
    to url: URL
) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let lines = try samples.map { try String(decoding: encoder.encode($0), as: UTF8.self) }
    try Data((lines.joined(separator: "\n") + "\n").utf8).write(
        to: url,
        options: .atomic
    )
}

func writeIdleCPUFixture(_ samples: [Double], to url: URL) throws {
    let receipt = IdleCPUProcessReceipt(
        rootProcessID: 42,
        bundleIdentifier: "com.oneview.viewer",
        baselineEngineProcessIDs: [7, 11],
        sampleIntervalMilliseconds: 250,
        processScope: "fixture application and WebKit processes",
        samplesCorePercent: samples
    )
    try JSONEncoder().encode(receipt).write(to: url, options: .atomic)
}

func expectFailure(_ message: String, operation: () throws -> Void) throws {
    do {
        try operation()
    } catch {
        return
    }
    throw TraceAnalysisError.selfTest(message)
}

func traceRow(
    time: UInt64,
    event: String,
    identifier: String,
    name: String
) -> String {
    """
    <row>
      <event-time>\(time)</event-time>
      <event-type fmt="\(event)">\(event)</event-type>
      <os-signpost-identifier>\(identifier)</os-signpost-identifier>
      <signpost-name fmt="\(name)">\(name)</signpost-name>
    </row>
    """
}
