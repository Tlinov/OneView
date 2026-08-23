import CryptoKit
import Darwin
import Foundation

struct TraceIntervalMetric: Codable, Equatable {
    let samplesMilliseconds: [Double]
    let p95Milliseconds: Double
    let maximumMilliseconds: Double

    func validate() throws {
        guard !samplesMilliseconds.isEmpty,
              samplesMilliseconds.allSatisfy({ $0.isFinite && $0 >= 0 })
        else { throw TraceAnalysisError.invalidMetric }
        let rebuilt = PresentationTraceAnalyzer.metric(samplesMilliseconds)
        guard rebuilt.p95Milliseconds == p95Milliseconds,
              rebuilt.maximumMilliseconds == maximumMilliseconds
        else { throw TraceAnalysisError.invalidMetric }
    }
}

struct PresentationTraceMemory: Codable, Equatable {
    let samplesBytes: [UInt64]
    let baselineBytes: UInt64
    let peakBytes: UInt64
    let finalBytes: UInt64
    let peakIncreaseBytes: UInt64
    let finalIncreaseBytes: UInt64
    let monotonicallyIncreasing: Bool

    func validate(expectedSampleCount: Int) throws {
        guard samplesBytes.count == expectedSampleCount,
              let first = samplesBytes.first,
              let last = samplesBytes.last
        else {
            throw TraceAnalysisError.memorySampleCount(
                expected: expectedSampleCount,
                actual: samplesBytes.count
            )
        }
        let peak = samplesBytes.max() ?? first
        let monotonic = samplesBytes.count > 2
            && zip(samplesBytes, samplesBytes.dropFirst()).allSatisfy { $1 > $0 }
        guard baselineBytes == first,
              finalBytes == last,
              peakBytes == peak,
              peakIncreaseBytes == Self.increase(from: first, to: peak),
              finalIncreaseBytes == Self.increase(from: first, to: last),
              monotonicallyIncreasing == monotonic
        else { throw TraceAnalysisError.invalidMemoryEvidence }
    }

    private static func increase(from baseline: UInt64, to value: UInt64) -> UInt64 {
        value > baseline ? value - baseline : 0
    }
}

struct PresentationIdleCPUMetric: Codable, Equatable {
    let rootProcessID: Int32
    let bundleIdentifier: String
    let baselineEngineProcessIDs: [Int32]
    let sampleIntervalMilliseconds: UInt32
    let processScope: String
    let samplesCorePercent: [Double]
    let p95CorePercent: Double

    init(_ receipt: IdleCPUProcessReceipt) {
        rootProcessID = receipt.rootProcessID
        bundleIdentifier = receipt.bundleIdentifier
        baselineEngineProcessIDs = receipt.baselineEngineProcessIDs
        sampleIntervalMilliseconds = receipt.sampleIntervalMilliseconds
        processScope = receipt.processScope
        let rounded = receipt.samplesCorePercent.map { ($0 * 100).rounded() / 100 }
        samplesCorePercent = rounded
        p95CorePercent = Self.p95(rounded)
    }

    func validate() throws {
        guard rootProcessID > 0,
              bundleIdentifier == "com.oneview.viewer",
              baselineEngineProcessIDs.allSatisfy({ $0 > 0 }),
              baselineEngineProcessIDs == Array(Set(baselineEngineProcessIDs)).sorted(),
              sampleIntervalMilliseconds > 0,
              !processScope.isEmpty,
              !samplesCorePercent.isEmpty,
              samplesCorePercent.allSatisfy({ $0.isFinite && $0 >= 0 }),
              p95CorePercent == Self.p95(samplesCorePercent)
        else { throw TraceAnalysisError.invalidIdleCPUEvidence }
    }

    private static func p95(_ samples: [Double]) -> Double {
        let sorted = samples.sorted()
        let index = max(Int(ceil(Double(sorted.count) * 0.95)) - 1, 0)
        return sorted[index]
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

struct PresentationTraceIdentity: Codable, Equatable {
    let budgetSchemaVersion: Int
    let budgetHash: String
    let corpusHash: String
    let commit: String

    func validate(budget: TraceBudgetSnapshot, currentCommit: String) throws {
        guard budgetSchemaVersion == budget.manifest.schemaVersion,
              budgetHash == budget.contentHash
        else { throw TraceAnalysisError.budgetIdentity }
        guard Self.isSHA256(corpusHash) else { throw TraceAnalysisError.corpusIdentity }
        guard Self.isRevision(commit), Self.isRevision(currentCommit) else {
            throw TraceAnalysisError.commitIdentity
        }
        guard commit.lowercased() == currentCommit.lowercased() else {
            throw TraceAnalysisError.commitMismatch(expected: currentCommit, actual: commit)
        }
    }

    static func isRevision(_ value: String) -> Bool {
        (value.count == 40 || value.count == 64) && value.allSatisfy(\.isHexDigit)
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy(\.isHexDigit)
    }
}

struct TraceMainThreadBudget: Codable, Equatable {
    let presentationCommitMaximumMilliseconds: Double
}

struct TraceProfileBudget: Codable, Equatable {
    let maximumAnimationHitches: Int
    let maximumPotentialHangs: Int
    let peakResidentIncreaseBytes: UInt64
    let finalResidentIncreaseBytes: UInt64
    let allowsMonotonicResidentGrowth: Bool
}

struct TraceIdleBudget: Codable, Equatable {
    let pausedSVGMaximumCorePercent: Double
    let pausedVideoMaximumCorePercent: Double
}

struct TraceBudgetManifest: Codable, Equatable {
    let schemaVersion: Int
    let mainThread: TraceMainThreadBudget
    let profile: TraceProfileBudget
    let idle: TraceIdleBudget
}

struct TraceBudgetSnapshot {
    let manifest: TraceBudgetManifest
    let contentHash: String
}

enum TraceBudgetCatalog {
    static let currentSchemaVersion = 1

    static func load(from url: URL) throws -> TraceBudgetSnapshot {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let manifest = try JSONDecoder().decode(TraceBudgetManifest.self, from: data)
        guard manifest.schemaVersion == currentSchemaVersion,
              manifest.mainThread.presentationCommitMaximumMilliseconds.isFinite,
              manifest.mainThread.presentationCommitMaximumMilliseconds > 0,
              manifest.profile.maximumAnimationHitches >= 0,
              manifest.profile.maximumPotentialHangs >= 0,
              manifest.profile.peakResidentIncreaseBytes > 0,
              manifest.profile.finalResidentIncreaseBytes > 0,
              manifest.profile.finalResidentIncreaseBytes
              <= manifest.profile.peakResidentIncreaseBytes,
              manifest.idle.pausedSVGMaximumCorePercent.isFinite,
              manifest.idle.pausedSVGMaximumCorePercent > 0,
              manifest.idle.pausedVideoMaximumCorePercent.isFinite,
              manifest.idle.pausedVideoMaximumCorePercent > 0
        else { throw TraceAnalysisError.invalidBudget }
        return TraceBudgetSnapshot(manifest: manifest, contentHash: sha256(data))
    }
}

struct PresentationTraceEnvironment: Codable, Equatable {
    let generatedAt: String
    let hardwareModel: String
    let operatingSystem: String
    let instrumentsVersion: String
}

struct PresentationTraceReceipt: Codable, Equatable {
    let identity: PresentationTraceIdentity
    let environment: PresentationTraceEnvironment
    let requestedTransitions: Int
    let committedTransitions: Int
    let hitchCount: Int
    let potentialHangCount: Int
    let intervals: [String: TraceIntervalMetric]
    let memory: PresentationTraceMemory
    let pausedSVGCPU: PresentationIdleCPUMetric
    let pausedVideoCPU: PresentationIdleCPUMetric
    let mainThreadBudget: TraceMainThreadBudget
    let profileBudget: TraceProfileBudget
    let idleBudget: TraceIdleBudget

    func validate(budget: TraceBudgetSnapshot, currentCommit: String) throws {
        try identity.validate(budget: budget, currentCommit: currentCommit)
        guard mainThreadBudget == budget.manifest.mainThread,
              profileBudget == budget.manifest.profile,
              idleBudget == budget.manifest.idle
        else { throw TraceAnalysisError.budgetIdentity }
        guard requestedTransitions > 0,
              committedTransitions == requestedTransitions
        else {
            throw TraceAnalysisError.commitCount(
                expected: requestedTransitions,
                actual: committedTransitions
            )
        }
        guard hitchCount <= profileBudget.maximumAnimationHitches else {
            throw TraceAnalysisError.hitches(hitchCount)
        }
        guard potentialHangCount <= profileBudget.maximumPotentialHangs else {
            throw TraceAnalysisError.potentialHangs(potentialHangCount)
        }
        for name in [
            "CommitPresentation",
            "MakePresentationSurface",
            "UpdatePresentation",
            "MountPresentation",
        ] {
            guard let metric = intervals[name] else {
                throw TraceAnalysisError.missingInterval(name)
            }
            try metric.validate()
            guard metric.maximumMilliseconds
                <= mainThreadBudget.presentationCommitMaximumMilliseconds
            else {
                throw TraceAnalysisError.commit(
                    name: name,
                    milliseconds: metric.maximumMilliseconds
                )
            }
        }
        for name in ["MakePresentationSurface", "MountPresentation"] {
            guard intervals[name]?.samplesMilliseconds.count == requestedTransitions else {
                throw TraceAnalysisError.commitCount(
                    expected: requestedTransitions,
                    actual: intervals[name]?.samplesMilliseconds.count ?? 0
                )
            }
        }
        guard let displayMetric = intervals["StateToDisplayPresentation"] else {
            throw TraceAnalysisError.missingInterval("StateToDisplayPresentation")
        }
        try displayMetric.validate()
        guard displayMetric.samplesMilliseconds.count == requestedTransitions else {
            throw TraceAnalysisError.commitCount(
                expected: requestedTransitions,
                actual: displayMetric.samplesMilliseconds.count
            )
        }
        for metric in intervals.values {
            try metric.validate()
        }
        try memory.validate(expectedSampleCount: requestedTransitions + 1)
        guard memory.peakIncreaseBytes <= profileBudget.peakResidentIncreaseBytes else {
            throw TraceAnalysisError.peakMemory(memory.peakIncreaseBytes)
        }
        guard memory.finalIncreaseBytes <= profileBudget.finalResidentIncreaseBytes else {
            throw TraceAnalysisError.finalMemory(memory.finalIncreaseBytes)
        }
        guard profileBudget.allowsMonotonicResidentGrowth || !memory.monotonicallyIncreasing else {
            throw TraceAnalysisError.monotonicMemory
        }
        try pausedSVGCPU.validate()
        try pausedVideoCPU.validate()
        guard pausedSVGCPU.p95CorePercent <= idleBudget.pausedSVGMaximumCorePercent else {
            throw TraceAnalysisError.idleCPU(
                family: "SVG",
                corePercent: pausedSVGCPU.p95CorePercent
            )
        }
        guard pausedVideoCPU.p95CorePercent <= idleBudget.pausedVideoMaximumCorePercent else {
            throw TraceAnalysisError.idleCPU(
                family: "video",
                corePercent: pausedVideoCPU.p95CorePercent
            )
        }
    }
}

enum TraceAnalysisError: LocalizedError {
    case invalidArguments
    case invalidBudget
    case budgetIdentity
    case corpusIdentity
    case commitIdentity
    case commitMismatch(expected: String, actual: String)
    case missingRows
    case missingInterval(String)
    case invalidMetric
    case invalidMemoryEvidence
    case invalidIdleCPUEvidence
    case commitCount(expected: Int, actual: Int)
    case memorySampleCount(expected: Int, actual: Int)
    case hitches(Int)
    case potentialHangs(Int)
    case commit(name: String, milliseconds: Double)
    case peakMemory(UInt64)
    case finalMemory(UInt64)
    case monotonicMemory
    case idleCPU(family: String, corePercent: Double)
    case selfTest(String)

    var errorDescription: String? {
        switch self {
        case .invalidArguments:
            "usage: analyze-presentation-trace.swift POI_XML HITCHES_XML HANGS_XML RSS_TXT SVG_CPU_JSON VIDEO_CPU_JSON BUDGET_JSON CORPUS_DIRECTORY OUTPUT_JSON TRANSITIONS COMMIT INSTRUMENTS_VERSION"
        case .invalidBudget:
            "The release performance budget manifest is invalid."
        case .budgetIdentity:
            "The receipt does not contain the current release budget version and hash."
        case .corpusIdentity:
            "The receipt corpus hash is invalid."
        case .commitIdentity:
            "The receipt source revision is invalid."
        case let .commitMismatch(expected, actual):
            "The receipt belongs to commit \(actual); current commit is \(expected)."
        case .missingRows:
            "The trace contains no presentation intervals or RSS samples."
        case let .missingInterval(name):
            "The trace contains no \(name) interval."
        case .invalidMetric:
            "A trace interval metric is empty or inconsistent with its samples."
        case .invalidMemoryEvidence:
            "The resident-memory summary is inconsistent with its samples."
        case .invalidIdleCPUEvidence:
            "Paused presentation CPU evidence is empty or inconsistent."
        case let .commitCount(expected, actual):
            "The trace contains \(actual) commits for \(expected) requested transitions."
        case let .memorySampleCount(expected, actual):
            "The trace contains \(actual) RSS samples; expected \(expected)."
        case let .hitches(count):
            "The trace contains \(count) animation hitches."
        case let .potentialHangs(count):
            "The trace contains \(count) potential hangs."
        case let .commit(name, milliseconds):
            "\(name) maximum is \(milliseconds) ms."
        case let .peakMemory(bytes):
            "Peak resident-memory increase is \(bytes) bytes."
        case let .finalMemory(bytes):
            "Final resident-memory increase is \(bytes) bytes."
        case .monotonicMemory:
            "Resident memory increased at every sample."
        case let .idleCPU(family, corePercent):
            "Paused \(family) p95 CPU is \(corePercent)% of one core."
        case let .selfTest(message):
            "Trace analyzer self-test failed: \(message)"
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
        svgCPUURL: URL,
        videoCPUURL: URL,
        budgetURL: URL,
        corpusDirectory: URL,
        requestedTransitions: Int,
        reportedCommit: String,
        currentCommit: String,
        instrumentsVersion: String
    ) throws -> PresentationTraceReceipt {
        let budget = try TraceBudgetCatalog.load(from: budgetURL)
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

        let rssSamples = try residentSamples(at: rssURL)
        guard !rows.isEmpty, let baseline = rssSamples.first, let final = rssSamples.last else {
            throw TraceAnalysisError.missingRows
        }
        let peak = rssSamples.max() ?? baseline
        let monotonicallyIncreasing = rssSamples.count > 2
            && zip(rssSamples, rssSamples.dropFirst()).allSatisfy { $1 > $0 }
        let metrics = intervals.mapValues(Self.metric)
        let identity = try PresentationTraceIdentity(
            budgetSchemaVersion: budget.manifest.schemaVersion,
            budgetHash: budget.contentHash,
            corpusHash: corpusHash(directory: corpusDirectory),
            commit: reportedCommit.lowercased()
        )
        let receipt = try PresentationTraceReceipt(
            identity: identity,
            environment: PresentationTraceEnvironment(
                generatedAt: ISO8601DateFormatter().string(from: Date()),
                hardwareModel: Self.hardwareModel(),
                operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
                instrumentsVersion: instrumentsVersion
            ),
            requestedTransitions: requestedTransitions,
            committedTransitions: metrics["MountPresentation"]?.samplesMilliseconds.count ?? 0,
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
            pausedSVGCPU: PresentationIdleCPUMetric(idleCPUReceipt(at: svgCPUURL)),
            pausedVideoCPU: PresentationIdleCPUMetric(idleCPUReceipt(at: videoCPUURL)),
            mainThreadBudget: budget.manifest.mainThread,
            profileBudget: budget.manifest.profile,
            idleBudget: budget.manifest.idle
        )
        try receipt.validate(budget: budget, currentCommit: currentCommit)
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

    private func idleCPUReceipt(at url: URL) throws -> IdleCPUProcessReceipt {
        try JSONDecoder().decode(
            IdleCPUProcessReceipt.self,
            from: Data(contentsOf: url, options: .mappedIfSafe)
        )
    }

    private func residentSamples(at url: URL) throws -> [UInt64] {
        try sampleLines(at: url).map { line in
            guard let value = UInt64(line) else {
                throw TraceAnalysisError.invalidMemoryEvidence
            }
            return value
        }
    }

    private func sampleLines(at url: URL) throws -> [String] {
        try String(contentsOf: url, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func metric(_ samples: [Double]) -> TraceIntervalMetric {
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

func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func corpusHash(directory: URL) throws -> String {
    guard let enumerator = FileManager.default.enumerator(
        at: directory,
        includingPropertiesForKeys: [.isRegularFileKey],
        options: [.skipsHiddenFiles]
    ) else { throw TraceAnalysisError.corpusIdentity }
    let files = try enumerator.compactMap { value -> URL? in
        guard let url = value as? URL,
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { return nil }
        return url
    }
    guard !files.isEmpty else { throw TraceAnalysisError.corpusIdentity }
    let components = try files.map { url in
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let relativePath = String(url.path.dropFirst(directory.path.count + 1))
        return "\(relativePath)|\(data.count)|\(sha256(data))"
    }.sorted()
    let canonical = components.map { "\($0.utf8.count):\($0)" }.joined(separator: "\n")
    return sha256(Data(canonical.utf8))
}

func repositoryCommit(from url: URL) throws -> String {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", url.path, "rev-parse", "--verify", "HEAD"]
    process.standardOutput = output
    process.standardError = Pipe()
    try process.run()
    process.waitUntilExit()
    let revision = String(
        decoding: output.fileHandleForReading.readDataToEndOfFile(),
        as: UTF8.self
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    guard process.terminationStatus == 0, PresentationTraceIdentity.isRevision(revision) else {
        throw TraceAnalysisError.commitIdentity
    }
    return revision.lowercased()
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

    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let budgetURL = root.appendingPathComponent(
        "Sources/OneView/Resources/ReleasePerformanceBudgets.json"
    )
    let commit = try repositoryCommit(from: root)
    let fixtures = try makeSelfTestFixtures(in: directory)
    let analyzer = PresentationTraceAnalyzer()
    let receipt = try analyzer.analyze(
        pointsOfInterestURL: fixtures.points,
        hitchesURL: fixtures.hitches,
        hangsURL: fixtures.hangs,
        rssURL: fixtures.rss,
        svgCPUURL: fixtures.svgCPU,
        videoCPUURL: fixtures.videoCPU,
        budgetURL: budgetURL,
        corpusDirectory: fixtures.corpus,
        requestedTransitions: 20,
        reportedCommit: commit,
        currentCommit: commit,
        instrumentsVersion: "self-test"
    )
    guard receipt.committedTransitions == 20,
          receipt.intervals["CommitPresentation"]?.maximumMilliseconds == 0.5,
          receipt.intervals["MakePresentationSurface"]?.samplesMilliseconds.count == 20,
          receipt.intervals["MakePresentationSurface"]?.maximumMilliseconds == 0.3,
          receipt.intervals["MountPresentation"]?.samplesMilliseconds.count == 20,
          receipt.intervals["MountPresentation"]?.maximumMilliseconds == 0.4,
          receipt.intervals["StateToDisplayPresentation"]?.samplesMilliseconds.count == 20,
          receipt.intervals["UpdatePresentation"]?.samplesMilliseconds.count == 2,
          receipt.pausedSVGCPU.p95CorePercent == 0.2,
          !receipt.memory.monotonicallyIncreasing
    else { throw TraceAnalysisError.selfTest("valid receipt changed") }

    try expectFailure("potential hangs were accepted") {
        try Data("<trace-query-result><row/></trace-query-result>".utf8)
            .write(to: fixtures.hangs, options: .atomic)
        _ = try analyzer.analyze(
            pointsOfInterestURL: fixtures.points,
            hitchesURL: fixtures.hitches,
            hangsURL: fixtures.hangs,
            rssURL: fixtures.rss,
            svgCPUURL: fixtures.svgCPU,
            videoCPUURL: fixtures.videoCPU,
            budgetURL: budgetURL,
            corpusDirectory: fixtures.corpus,
            requestedTransitions: 20,
            reportedCommit: commit,
            currentCommit: commit,
            instrumentsVersion: "self-test"
        )
    }
    try Data("<trace-query-result><node/></trace-query-result>".utf8)
        .write(to: fixtures.hangs, options: .atomic)

    try expectFailure("paused SVG CPU over budget was accepted") {
        try writeIdleCPUFixture([1.01], to: fixtures.svgCPU)
        _ = try analyzer.analyze(
            pointsOfInterestURL: fixtures.points,
            hitchesURL: fixtures.hitches,
            hangsURL: fixtures.hangs,
            rssURL: fixtures.rss,
            svgCPUURL: fixtures.svgCPU,
            videoCPUURL: fixtures.videoCPU,
            budgetURL: budgetURL,
            corpusDirectory: fixtures.corpus,
            requestedTransitions: 20,
            reportedCommit: commit,
            currentCommit: commit,
            instrumentsVersion: "self-test"
        )
    }
    try writeIdleCPUFixture([0.2, 0.1], to: fixtures.svgCPU)

    let otherCommit = commit.first == "0"
        ? String(repeating: "1", count: commit.count)
        : String(repeating: "0", count: commit.count)
    try expectFailure("receipt from another commit was accepted") {
        try receipt.validate(
            budget: TraceBudgetCatalog.load(from: budgetURL),
            currentCommit: otherCommit
        )
    }
}

private struct SelfTestFixtures {
    let points: URL
    let hitches: URL
    let hangs: URL
    let rss: URL
    let svgCPU: URL
    let videoCPU: URL
    let corpus: URL
}

private func makeSelfTestFixtures(in directory: URL) throws -> SelfTestFixtures {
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
    let rss = directory.appendingPathComponent("rss.txt")
    let svgCPU = directory.appendingPathComponent("svg-cpu.json")
    let videoCPU = directory.appendingPathComponent("video-cpu.json")
    let corpus = directory.appendingPathComponent("Corpus", isDirectory: true)
    try FileManager.default.createDirectory(at: corpus, withIntermediateDirectories: true)
    try Data("fixture".utf8).write(to: corpus.appendingPathComponent("fixture.txt"))
    try Data("<trace-query-result><node>\(rows)</node></trace-query-result>".utf8)
        .write(to: points)
    try Data("<trace-query-result><node/></trace-query-result>".utf8).write(to: hitches)
    try Data("<trace-query-result><node/></trace-query-result>".utf8).write(to: hangs)
    let rssSamples = (0 ... 20).map { $0.isMultiple(of: 3) ? 100_000_000 : 101_000_000 }
    try Data((rssSamples.map(String.init).joined(separator: "\n") + "\n").utf8).write(to: rss)
    try writeIdleCPUFixture([0.2, 0.1], to: svgCPU)
    try writeIdleCPUFixture([0.3, 0.2], to: videoCPU)
    return SelfTestFixtures(
        points: points,
        hitches: hitches,
        hangs: hangs,
        rss: rss,
        svgCPU: svgCPU,
        videoCPU: videoCPU,
        corpus: corpus
    )
}

private func writeIdleCPUFixture(_ samples: [Double], to url: URL) throws {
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

func runCommand() throws {
    let arguments = CommandLine.arguments
    if arguments.count == 2, arguments[1] == "--self-test" {
        try runSelfTest()
        print("Presentation trace analyzer self-test passed")
        return
    }

    guard arguments.count == 13, let transitions = Int(arguments[10]) else {
        throw TraceAnalysisError.invalidArguments
    }
    let budgetURL = URL(fileURLWithPath: arguments[7])
    let currentCommit = try repositoryCommit(from: budgetURL.deletingLastPathComponent())
    let receipt = try PresentationTraceAnalyzer().analyze(
        pointsOfInterestURL: URL(fileURLWithPath: arguments[1]),
        hitchesURL: URL(fileURLWithPath: arguments[2]),
        hangsURL: URL(fileURLWithPath: arguments[3]),
        rssURL: URL(fileURLWithPath: arguments[4]),
        svgCPUURL: URL(fileURLWithPath: arguments[5]),
        videoCPUURL: URL(fileURLWithPath: arguments[6]),
        budgetURL: budgetURL,
        corpusDirectory: URL(fileURLWithPath: arguments[8], isDirectory: true),
        requestedTransitions: transitions,
        reportedCommit: arguments[11],
        currentCommit: currentCommit,
        instrumentsVersion: arguments[12]
    )
    let outputURL = URL(fileURLWithPath: arguments[9])
    try write(receipt, to: outputURL)
    print(
        "OneView presentation trace: \(receipt.committedTransitions) commits, "
            + "\(receipt.hitchCount) hitches, \(receipt.potentialHangCount) potential hangs"
    )
    print(
        "Paused CPU p95: SVG \(receipt.pausedSVGCPU.p95CorePercent)%, "
            + "video \(receipt.pausedVideoCPU.p95CorePercent)%"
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
