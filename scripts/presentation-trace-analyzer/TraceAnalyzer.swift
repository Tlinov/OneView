import CryptoKit
import Darwin
import Foundation

struct PresentationTraceAnalyzer {
    private struct ResolvedValue {
        let raw: String
        let formatted: String
    }

    private struct BeginInterval {
        let name: String
        let nanoseconds: UInt64
    }

    private struct CompletedInterval {
        let name: String
        let beginNanoseconds: UInt64
        let endNanoseconds: UInt64

        var milliseconds: Double {
            Double(endNanoseconds - beginNanoseconds) / 1_000_000
        }
    }

    private struct TraceEvent: Hashable {
        let process: String
        let eventType: String
        let identifier: String
        let name: String
        let nanoseconds: UInt64
    }

    func analyze(
        pointsOfInterestURL: URL,
        hitchesURL: URL,
        hangsURL: URL,
        boundaryRSSURL: URL,
        continuousRSSURL: URL,
        processCohortURL: URL,
        familyAcknowledgementsURL: URL,
        svgCPUURL: URL,
        videoCPUURL: URL,
        budgetURL: URL,
        corpusDirectory: URL,
        requestedTransitions: Int,
        continuousSampleIntervalMilliseconds: UInt32,
        reportedCommit: String,
        currentCommit: String,
        instrumentsVersion: String
    ) throws -> PresentationTraceReceipt {
        let budget = try TraceBudgetCatalog.load(from: budgetURL)
        let pointsDocument = try XMLDocument(contentsOf: pointsOfInterestURL)
        let references = try referenceValues(in: pointsDocument)
        let rows = try pointsDocument.nodes(forXPath: "//row").compactMap { $0 as? XMLElement }
        var beginnings: [String: BeginInterval] = [:]
        var completedIntervals: [CompletedInterval] = []
        var seenEvents: Set<TraceEvent> = []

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
            let event = TraceEvent(
                process: value(named: "process", in: row, references: references)?.formatted ?? "",
                eventType: eventType,
                identifier: identifier,
                name: name,
                nanoseconds: nanoseconds
            )
            guard seenEvents.insert(event).inserted else { continue }

            switch eventType {
            case "Begin":
                beginnings[identifier] = BeginInterval(name: name, nanoseconds: nanoseconds)
            case "End":
                guard let beginning = beginnings.removeValue(forKey: identifier),
                      beginning.name == name,
                      nanoseconds >= beginning.nanoseconds
                else { continue }
                completedIntervals.append(CompletedInterval(
                    name: name,
                    beginNanoseconds: beginning.nanoseconds,
                    endNanoseconds: nanoseconds
                ))
            default:
                continue
            }
        }

        let measurementScopes = completedIntervals.filter {
            $0.name == "ProfilePresentationTransitions"
        }
        guard measurementScopes.count == 1, let measurementScope = measurementScopes.first else {
            throw TraceAnalysisError.measurementScope(measurementScopes.count)
        }
        let measuredIntervals = completedIntervals.filter {
            $0.name != measurementScope.name
                && $0.beginNanoseconds >= measurementScope.beginNanoseconds
                && $0.endNanoseconds <= measurementScope.endNanoseconds
        }
        let intervals = Dictionary(grouping: measuredIntervals, by: \.name)
            .mapValues { $0.map(\.milliseconds) }

        let boundarySamples = try residentSamples(at: boundaryRSSURL)
        let continuousSamples = try residentSamples(at: continuousRSSURL)
        guard !rows.isEmpty,
              let baseline = boundarySamples.first?.residentBytes,
              let final = boundarySamples.last?.residentBytes,
              let continuousPeak = continuousSamples.map(\.residentBytes).max()
        else {
            throw TraceAnalysisError.missingRows
        }
        let monotonicallyIncreasing = PresentationTraceMemory.isMonotonicGrowth(
            boundarySamples.map(\.residentBytes)
        )
        let coverageSamples = continuousSamples.filter {
            $0.uptimeNanoseconds >= boundarySamples[0].uptimeNanoseconds
                && $0.uptimeNanoseconds <= boundarySamples[boundarySamples.count - 1]
                .uptimeNanoseconds
        }
        let continuousGaps = PresentationTraceMemory.gapMilliseconds(coverageSamples)
        let familyCoverage = try familyCoverage(at: familyAcknowledgementsURL)
        let processCohort = try JSONDecoder().decode(
            PresentationTraceProcessCohort.self,
            from: Data(contentsOf: processCohortURL, options: .mappedIfSafe)
        )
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
            familyCoverage: familyCoverage,
            hitchCount: rowCount(in: hitchesURL, within: measurementScope),
            potentialHangCount: rowCount(in: hangsURL, within: measurementScope),
            intervals: metrics,
            memory: PresentationTraceMemory(
                exactMountBoundarySamples: boundarySamples,
                continuousSamples: continuousSamples,
                continuousSampleIntervalMilliseconds: continuousSampleIntervalMilliseconds,
                continuousMaximumGapMilliseconds: continuousGaps.max() ?? 0,
                continuousP95GapMilliseconds: PresentationTraceMemory.p95(continuousGaps),
                continuousMissedDeadlineCount: continuousGaps.count(where: {
                    $0 > Double(continuousSampleIntervalMilliseconds * 2)
                }),
                baselineBytes: baseline,
                continuousPeakBytes: continuousPeak,
                finalBytes: final,
                peakIncreaseBytes: continuousPeak > baseline ? continuousPeak - baseline : 0,
                finalIncreaseBytes: final > baseline ? final - baseline : 0,
                monotonicallyIncreasing: monotonicallyIncreasing,
                processCohort: processCohort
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

    private func rowCount(in url: URL, within scope: CompletedInterval) throws -> Int {
        let document = try XMLDocument(contentsOf: url)
        let references = try referenceValues(in: document)
        let rows = try document.nodes(forXPath: "//row").compactMap { $0 as? XMLElement }
        var uniqueRows: Set<String> = []
        return rows.count { row in
            guard uniqueRows.insert(row.xmlString).inserted else { return false }
            guard let startValue = value(
                named: "start-time",
                in: row,
                references: references
            ), let start = UInt64(startValue.raw)
            else { return true }
            return start >= scope.beginNanoseconds && start <= scope.endNanoseconds
        }
    }

    private func idleCPUReceipt(at url: URL) throws -> IdleCPUProcessReceipt {
        try JSONDecoder().decode(
            IdleCPUProcessReceipt.self,
            from: Data(contentsOf: url, options: .mappedIfSafe)
        )
    }

    private func residentSamples(at url: URL) throws -> [PresentationTraceResidentSample] {
        try sampleLines(at: url).map { line in
            do {
                return try JSONDecoder().decode(
                    PresentationTraceResidentSample.self,
                    from: Data(line.utf8)
                )
            } catch {
                throw TraceAnalysisError.invalidMemoryEvidence
            }
        }
    }

    private func familyCoverage(at url: URL) throws -> PresentationTraceFamilyCoverage {
        var mounts: [PresentationTraceFamilyMount] = []
        var counts: [String: Int] = [:]
        for line in try sampleLines(at: url) {
            let fields = line.split(separator: "|", omittingEmptySubsequences: false)
            guard fields.count == 3,
                  let targetOrdinal = Int(fields[0])
            else {
                throw TraceAnalysisError.invalidFamilyCoverage
            }
            let mount = PresentationTraceFamilyMount(
                targetOrdinal: targetOrdinal,
                expectedFamily: String(fields[1]),
                actualFamily: String(fields[2])
            )
            mounts.append(mount)
            counts[mount.actualFamily, default: 0] += 1
        }
        return PresentationTraceFamilyCoverage(mounts: mounts, counts: counts)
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

func verifyPresentationTraceReceipt(
    at receiptURL: URL,
    budgetURL: URL,
    corpusDirectory: URL,
    currentCommit: String
) throws {
    let receipt = try JSONDecoder().decode(
        PresentationTraceReceipt.self,
        from: Data(contentsOf: receiptURL, options: .mappedIfSafe)
    )
    try receipt.validate(
        budget: TraceBudgetCatalog.load(from: budgetURL),
        currentCommit: currentCommit
    )
    let packagedCorpusHash = try corpusHash(directory: corpusDirectory)
    guard receipt.identity.corpusHash == packagedCorpusHash else {
        throw TraceAnalysisError.corpusIdentity
    }
}
