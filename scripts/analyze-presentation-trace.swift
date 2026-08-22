import Darwin
import Foundation

struct TraceIntervalMetric: Codable, Equatable {
    let samplesMilliseconds: [Double]
    let p95Milliseconds: Double
    let maximumMilliseconds: Double
}

struct PresentationTraceMemory: Codable, Equatable {
    let samplesBytes: [UInt64]
    let baselineBytes: UInt64
    let peakBytes: UInt64
    let finalBytes: UInt64
    let peakIncreaseBytes: UInt64
    let finalIncreaseBytes: UInt64
    let monotonicallyIncreasing: Bool
}

struct PresentationTraceBudgets: Codable, Equatable {
    let expectedCommittedTransitions: Int
    let maximumHitches: Int
    let firstExactFrameP95Milliseconds: Double
    let commitMaximumMilliseconds: Double
    let maximumPeakMemoryIncreaseBytes: UInt64
    let maximumFinalMemoryIncreaseBytes: UInt64
}

struct PresentationTraceEnvironment: Codable, Equatable {
    let generatedAt: String
    let commit: String
    let hardwareModel: String
    let operatingSystem: String
    let instrumentsVersion: String
}

struct PresentationTraceReceipt: Codable, Equatable {
    let environment: PresentationTraceEnvironment
    let requestedTransitions: Int
    let committedTransitions: Int
    let hitchCount: Int
    let potentialHangCount: Int
    let intervals: [String: TraceIntervalMetric]
    let memory: PresentationTraceMemory
    let budgets: PresentationTraceBudgets

    func validate() throws {
        guard committedTransitions == budgets.expectedCommittedTransitions else {
            throw TraceAnalysisError.commitCount(
                expected: budgets.expectedCommittedTransitions,
                actual: committedTransitions
            )
        }
        guard hitchCount <= budgets.maximumHitches else {
            throw TraceAnalysisError.hitches(hitchCount)
        }
        if let firstFrame = intervals["FirstExactFrame"] {
            guard firstFrame.p95Milliseconds <= budgets.firstExactFrameP95Milliseconds else {
                throw TraceAnalysisError.firstFrame(firstFrame.p95Milliseconds)
            }
        }
        for name in ["CommitPresentation", "UpdatePresentation"] {
            if let commit = intervals[name] {
                guard commit.maximumMilliseconds <= budgets.commitMaximumMilliseconds else {
                    throw TraceAnalysisError.commit(name: name, milliseconds: commit.maximumMilliseconds)
                }
            }
        }
        guard memory.peakIncreaseBytes <= budgets.maximumPeakMemoryIncreaseBytes else {
            throw TraceAnalysisError.peakMemory(memory.peakIncreaseBytes)
        }
        guard memory.finalIncreaseBytes <= budgets.maximumFinalMemoryIncreaseBytes else {
            throw TraceAnalysisError.finalMemory(memory.finalIncreaseBytes)
        }
        guard !memory.monotonicallyIncreasing else {
            throw TraceAnalysisError.monotonicMemory
        }
    }
}

enum TraceAnalysisError: LocalizedError {
    case invalidArguments
    case missingRows
    case commitCount(expected: Int, actual: Int)
    case memorySampleCount(expected: Int, actual: Int)
    case hitches(Int)
    case firstFrame(Double)
    case commit(name: String, milliseconds: Double)
    case peakMemory(UInt64)
    case finalMemory(UInt64)
    case monotonicMemory

    var errorDescription: String? {
        switch self {
        case .invalidArguments:
            "usage: analyze-presentation-trace.swift POI_XML HITCHES_XML HANGS_XML RSS_TXT OUTPUT_JSON TRANSITIONS COMMIT INSTRUMENTS_VERSION"
        case .missingRows:
            "The trace contains no presentation intervals or RSS samples."
        case let .commitCount(expected, actual):
            "The trace contains \(actual) commits for \(expected) requested transitions."
        case let .memorySampleCount(expected, actual):
            "The trace contains \(actual) RSS samples; expected \(expected)."
        case let .hitches(count):
            "The trace contains \(count) animation hitches."
        case let .firstFrame(milliseconds):
            "FirstExactFrame p95 is \(milliseconds) ms."
        case let .commit(name, milliseconds):
            "\(name) maximum is \(milliseconds) ms."
        case let .peakMemory(bytes):
            "Peak resident-memory increase is \(bytes) bytes."
        case let .finalMemory(bytes):
            "Final resident-memory increase is \(bytes) bytes."
        case .monotonicMemory:
            "Resident memory increased at every sample."
        }
    }
}

struct PresentationTraceAnalyzer {
    private struct ResolvedValue {
        let raw: String
        let formatted: String
    }

    private struct BeginInterval {
        let name: String
        let nanoseconds: UInt64
    }

    func analyze(
        pointsOfInterestURL: URL,
        hitchesURL: URL,
        hangsURL: URL,
        rssURL: URL,
        requestedTransitions: Int,
        commit: String,
        instrumentsVersion: String
    ) throws -> PresentationTraceReceipt {
        let pointsDocument = try XMLDocument(contentsOf: pointsOfInterestURL)
        let references = try referenceValues(in: pointsDocument)
        let rows = try pointsDocument.nodes(forXPath: "//row").compactMap { $0 as? XMLElement }
        var beginnings: [String: BeginInterval] = [:]
        var intervals: [String: [Double]] = [:]

        for row in rows {
            guard let eventType = value(named: "event-type", in: row, references: references)?.formatted,
                  let identifier = value(
                      named: "os-signpost-identifier",
                      in: row,
                      references: references
                  )?.raw,
                  let name = value(named: "signpost-name", in: row, references: references)?.formatted,
                  let time = value(named: "event-time", in: row, references: references)?.raw,
                  let nanoseconds = UInt64(time)
            else { continue }

            switch eventType {
            case "Begin":
                beginnings[identifier] = BeginInterval(name: name, nanoseconds: nanoseconds)
            case "End":
                guard let beginning = beginnings.removeValue(forKey: identifier),
                      beginning.name == name,
                      nanoseconds >= beginning.nanoseconds
                else { continue }
                intervals[name, default: []].append(
                    Double(nanoseconds - beginning.nanoseconds) / 1_000_000
                )
            default:
                continue
            }
        }

        let rssSamples = try String(contentsOf: rssURL, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .compactMap { UInt64($0.trimmingCharacters(in: .whitespaces)) }
        guard !rows.isEmpty, let baseline = rssSamples.first, let final = rssSamples.last else {
            throw TraceAnalysisError.missingRows
        }
        let expectedMemorySamples = requestedTransitions + 1
        guard rssSamples.count == expectedMemorySamples else {
            throw TraceAnalysisError.memorySampleCount(
                expected: expectedMemorySamples,
                actual: rssSamples.count
            )
        }
        let peak = rssSamples.max() ?? baseline
        let monotonicallyIncreasing = rssSamples.count > 2
            && zip(rssSamples, rssSamples.dropFirst()).allSatisfy { $1 > $0 }
        let metrics = intervals.mapValues(Self.metric)
        let budgets = PresentationTraceBudgets(
            expectedCommittedTransitions: requestedTransitions,
            maximumHitches: 0,
            firstExactFrameP95Milliseconds: 100,
            commitMaximumMilliseconds: 8,
            maximumPeakMemoryIncreaseBytes: 128 * 1024 * 1024,
            maximumFinalMemoryIncreaseBytes: 64 * 1024 * 1024
        )
        let receipt = try PresentationTraceReceipt(
            environment: PresentationTraceEnvironment(
                generatedAt: ISO8601DateFormatter().string(from: Date()),
                commit: commit,
                hardwareModel: Self.hardwareModel(),
                operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
                instrumentsVersion: instrumentsVersion
            ),
            requestedTransitions: requestedTransitions,
            committedTransitions: metrics["CommitPresentation"]?.samplesMilliseconds.count ?? 0,
            hitchCount: rowCount(in: hitchesURL),
            potentialHangCount: rowCount(in: hangsURL),
            intervals: metrics,
            memory: PresentationTraceMemory(
                samplesBytes: rssSamples,
                baselineBytes: baseline,
                peakBytes: peak,
                finalBytes: final,
                peakIncreaseBytes: peak > baseline ? peak - baseline : 0,
                finalIncreaseBytes: final > baseline ? final - baseline : 0,
                monotonicallyIncreasing: monotonicallyIncreasing
            ),
            budgets: budgets
        )
        try receipt.validate()
        return receipt
    }

    private func referenceValues(in document: XMLDocument) throws -> [String: ResolvedValue] {
        var references: [String: ResolvedValue] = [:]
        for case let element as XMLElement in try document.nodes(forXPath: "//*[@id]") {
            guard let id = element.attribute(forName: "id")?.stringValue else { continue }
            references[id] = ResolvedValue(
                raw: element.stringValue ?? "",
                formatted: element.attribute(forName: "fmt")?.stringValue
                    ?? element.stringValue
                    ?? ""
            )
        }
        return references
    }

    private func value(
        named name: String,
        in row: XMLElement,
        references: [String: ResolvedValue]
    ) -> ResolvedValue? {
        guard let element = row.elements(forName: name).first else { return nil }
        if let reference = element.attribute(forName: "ref")?.stringValue {
            return references[reference]
        }
        return ResolvedValue(
            raw: element.stringValue ?? "",
            formatted: element.attribute(forName: "fmt")?.stringValue
                ?? element.stringValue
                ?? ""
        )
    }

    private func rowCount(in url: URL) throws -> Int {
        try XMLDocument(contentsOf: url).nodes(forXPath: "//row").count
    }

    private static func metric(_ samples: [Double]) -> TraceIntervalMetric {
        let rounded = samples.map { ($0 * 100).rounded() / 100 }
        let sorted = rounded.sorted()
        let p95Index = max(Int(ceil(Double(sorted.count) * 0.95)) - 1, 0)
        return TraceIntervalMetric(
            samplesMilliseconds: rounded,
            p95Milliseconds: sorted[p95Index],
            maximumMilliseconds: sorted.last ?? 0
        )
    }

    private static func hardwareModel() -> String {
        var length = 0
        guard sysctlbyname("hw.model", nil, &length, nil, 0) == 0 else { return "unknown" }
        var bytes = [CChar](repeating: 0, count: length)
        guard sysctlbyname("hw.model", &bytes, &length, nil, 0) == 0 else { return "unknown" }
        return String(
            bytes: bytes.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) },
            encoding: .utf8
        ) ?? "unknown"
    }
}

func write(_ receipt: PresentationTraceReceipt, to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try encoder.encode(receipt).write(to: url, options: .atomic)
}

func runSelfTest() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("oneview-trace-analyzer-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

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
            identifier: "frame-\(index)",
            name: "FirstExactFrame"
        )
        nanoseconds += 4_000_000
        rows += traceRow(
            time: nanoseconds,
            event: "End",
            identifier: "frame-\(index)",
            name: "FirstExactFrame"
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
    let rss = directory.appendingPathComponent("rss.txt")
    try Data("<trace-query-result><node>\(rows)</node></trace-query-result>".utf8).write(to: points)
    try Data("<trace-query-result><node/></trace-query-result>".utf8).write(to: hitches)
    try Data("<trace-query-result><node/></trace-query-result>".utf8).write(to: hangs)
    let rssSamples = (0 ... 20).map { index in
        index.isMultiple(of: 3) ? 100_000_000 : 101_000_000
    }
    try Data((rssSamples.map(String.init).joined(separator: "\n") + "\n").utf8).write(to: rss)

    let receipt = try PresentationTraceAnalyzer().analyze(
        pointsOfInterestURL: points,
        hitchesURL: hitches,
        hangsURL: hangs,
        rssURL: rss,
        requestedTransitions: 20,
        commit: "self-test",
        instrumentsVersion: "self-test"
    )
    guard receipt.committedTransitions == 20,
          receipt.intervals["FirstExactFrame"]?.p95Milliseconds == 4,
          receipt.intervals["CommitPresentation"]?.maximumMilliseconds == 0.5,
          receipt.intervals["UpdatePresentation"]?.samplesMilliseconds.count == 2,
          !receipt.memory.monotonicallyIncreasing
    else { throw TraceAnalysisError.missingRows }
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

func runCommand() throws {
    let arguments = CommandLine.arguments
    if arguments.count == 2, arguments[1] == "--self-test" {
        try runSelfTest()
        print("Presentation trace analyzer self-test passed")
        return
    }

    guard arguments.count == 9 else { throw TraceAnalysisError.invalidArguments }
    let receipt = try PresentationTraceAnalyzer().analyze(
        pointsOfInterestURL: URL(fileURLWithPath: arguments[1]),
        hitchesURL: URL(fileURLWithPath: arguments[2]),
        hangsURL: URL(fileURLWithPath: arguments[3]),
        rssURL: URL(fileURLWithPath: arguments[4]),
        requestedTransitions: Int(arguments[6]) ?? 0,
        commit: arguments[7],
        instrumentsVersion: arguments[8]
    )
    let outputURL = URL(fileURLWithPath: arguments[5])
    try write(receipt, to: outputURL)
    print(
        "OneView presentation trace: \(receipt.committedTransitions) commits, "
            + "\(receipt.hitchCount) hitches, \(receipt.potentialHangCount) potential hangs observed"
    )
    print("Receipt: \(outputURL.path)")
}

do {
    try runCommand()
} catch {
    let message = "Presentation trace failed: \(error.localizedDescription)\n"
    FileHandle.standardError.write(Data(message.utf8))
    exit(1)
}
