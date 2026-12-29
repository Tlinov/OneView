import CryptoKit
import Darwin
import Foundation

func runSelfTest() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("oneview-trace-analyzer-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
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
        boundaryRSSURL: fixtures.boundaryRSS,
        continuousRSSURL: fixtures.continuousRSS,
        processCohortURL: fixtures.processCohort,
        familyAcknowledgementsURL: fixtures.familyAcknowledgements,
        svgCPUURL: fixtures.svgCPU,
        videoCPUURL: fixtures.videoCPU,
        budgetURL: budgetURL,
        corpusDirectory: fixtures.corpus,
        requestedTransitions: 20,
        continuousSampleIntervalMilliseconds: 15,
        reportedCommit: commit,
        currentCommit: commit,
        instrumentsVersion: "self-test"
    )
    guard receipt.committedTransitions == 20,
          receipt.intervals["CommitPresentation"]?.maximumMilliseconds == 0.5,
          receipt.intervals["MakePresentationSurface"]?.samplesMilliseconds.count == 22,
          receipt.intervals["MakePresentationSurface"]?.maximumMilliseconds == 0.3,
          receipt.intervals["UpdatePresentationSurface"]?.samplesMilliseconds.count == 22,
          receipt.intervals["UpdatePresentationSurface"]?.maximumMilliseconds == 0.35,
          receipt.intervals["MountPresentation"]?.samplesMilliseconds.count == 20,
          receipt.intervals["MountPresentation"]?.maximumMilliseconds == 0.4,
          receipt.intervals["StateToDisplayPresentation"]?.samplesMilliseconds.count == 20,
          receipt.intervals["UpdatePresentation"]?.samplesMilliseconds.count == 2,
          receipt.pausedSVGCPU.p95CorePercent == 0.2,
          receipt.familyCoverage.counts.count == 6,
          receipt.familyCoverage.mounts.count == 20,
          receipt.memory.processCohort.processes.count == 2,
          receipt.memory.exactMountBoundarySamples.count == 21,
          receipt.memory.continuousPeakBytes == 102_000_000,
          receipt.memory.continuousMaximumGapMilliseconds == 15,
          !receipt.memory.monotonicallyIncreasing
    else { throw TraceAnalysisError.selfTest("valid receipt changed") }

    let invalid = PresentationTraceResidentSample(
        uptimeNanoseconds: 1, residentBytes: 10, rootResidentBytes: 9, candidateEngineResidentBytes: 2, processIDs: [42, 43]
    )
    try expectFailure("inconsistent root and candidate RSS was accepted") {
        try invalid.validate(processCohort: receipt.memory.processCohort)
    }
    let receiptURL = directory.appendingPathComponent("receipt.json")
    try write(receipt, to: receiptURL)
    try verifyPresentationTraceReceipt(
        at: receiptURL,
        budgetURL: budgetURL,
        corpusDirectory: fixtures.corpus,
        currentCommit: commit
    )
    let corpusFixture = fixtures.corpus.appendingPathComponent("fixture.txt")
    try Data("tampered".utf8).write(to: corpusFixture, options: .atomic)
    try expectFailure("trace receipt accepted another packaged corpus") {
        try verifyPresentationTraceReceipt(
            at: receiptURL,
            budgetURL: budgetURL,
            corpusDirectory: fixtures.corpus,
            currentCommit: commit
        )
    }
    try Data("fixture".utf8).write(to: corpusFixture, options: .atomic)

    let noRefinementDirectory = directory.appendingPathComponent(
        "no-owner-refinement",
        isDirectory: true
    )
    try FileManager.default.createDirectory(
        at: noRefinementDirectory,
        withIntermediateDirectories: true
    )
    let noRefinement = try makeSelfTestFixtures(
        in: noRefinementDirectory,
        ownerUpdateDuration: nil
    )
    let noRefinementReceipt = try analyzer.analyze(
        pointsOfInterestURL: noRefinement.points,
        hitchesURL: noRefinement.hitches,
        hangsURL: noRefinement.hangs,
        boundaryRSSURL: noRefinement.boundaryRSS,
        continuousRSSURL: noRefinement.continuousRSS,
        processCohortURL: noRefinement.processCohort,
        familyAcknowledgementsURL: noRefinement.familyAcknowledgements,
        svgCPUURL: noRefinement.svgCPU,
        videoCPUURL: noRefinement.videoCPU,
        budgetURL: budgetURL,
        corpusDirectory: noRefinement.corpus,
        requestedTransitions: 20,
        continuousSampleIntervalMilliseconds: 15,
        reportedCommit: commit,
        currentCommit: commit,
        instrumentsVersion: "self-test"
    )
    guard noRefinementReceipt.intervals["UpdatePresentation"] == nil else {
        throw TraceAnalysisError.selfTest("absent owner refinement became an interval")
    }

    let slowRefinementDirectory = directory.appendingPathComponent(
        "slow-owner-refinement",
        isDirectory: true
    )
    try FileManager.default.createDirectory(
        at: slowRefinementDirectory,
        withIntermediateDirectories: true
    )
    let slowRefinement = try makeSelfTestFixtures(
        in: slowRefinementDirectory,
        ownerUpdateDuration: 8_004_000
    )
    try expectFailure("a slow optional owner refinement was accepted") {
        _ = try analyzer.analyze(
            pointsOfInterestURL: slowRefinement.points,
            hitchesURL: slowRefinement.hitches,
            hangsURL: slowRefinement.hangs,
            boundaryRSSURL: slowRefinement.boundaryRSS,
            continuousRSSURL: slowRefinement.continuousRSS,
            processCohortURL: slowRefinement.processCohort,
            familyAcknowledgementsURL: slowRefinement.familyAcknowledgements,
            svgCPUURL: slowRefinement.svgCPU,
            videoCPUURL: slowRefinement.videoCPU,
            budgetURL: budgetURL,
            corpusDirectory: slowRefinement.corpus,
            requestedTransitions: 20,
            continuousSampleIntervalMilliseconds: 15,
            reportedCommit: commit,
            currentCommit: commit,
            instrumentsVersion: "self-test"
        )
    }

    try expectFailure("potential hangs were accepted") {
        try Data("<trace-query-result><row/></trace-query-result>".utf8)
            .write(to: fixtures.hangs, options: .atomic)
        _ = try analyzer.analyze(
            pointsOfInterestURL: fixtures.points,
            hitchesURL: fixtures.hitches,
            hangsURL: fixtures.hangs,
            boundaryRSSURL: fixtures.boundaryRSS,
            continuousRSSURL: fixtures.continuousRSS,
            processCohortURL: fixtures.processCohort,
            familyAcknowledgementsURL: fixtures.familyAcknowledgements,
            svgCPUURL: fixtures.svgCPU,
            videoCPUURL: fixtures.videoCPU,
            budgetURL: budgetURL,
            corpusDirectory: fixtures.corpus,
            requestedTransitions: 20,
            continuousSampleIntervalMilliseconds: 15,
            reportedCommit: commit,
            currentCommit: commit,
            instrumentsVersion: "self-test"
        )
    }
    try Data("<trace-query-result><node/></trace-query-result>".utf8)
        .write(to: fixtures.hangs, options: .atomic)

    try expectFailure("paused SVG CPU over budget was accepted") {
        try writeIdleCPUFixture([1.004], to: fixtures.svgCPU)
        _ = try analyzer.analyze(
            pointsOfInterestURL: fixtures.points,
            hitchesURL: fixtures.hitches,
            hangsURL: fixtures.hangs,
            boundaryRSSURL: fixtures.boundaryRSS,
            continuousRSSURL: fixtures.continuousRSS,
            processCohortURL: fixtures.processCohort,
            familyAcknowledgementsURL: fixtures.familyAcknowledgements,
            svgCPUURL: fixtures.svgCPU,
            videoCPUURL: fixtures.videoCPU,
            budgetURL: budgetURL,
            corpusDirectory: fixtures.corpus,
            requestedTransitions: 20,
            continuousSampleIntervalMilliseconds: 15,
            reportedCommit: commit,
            currentCommit: commit,
            instrumentsVersion: "self-test"
        )
    }
    try writeIdleCPUFixture([0.2, 0.1], to: fixtures.svgCPU)

    guard PresentationTraceMemory.isMonotonicGrowth([100, 110, 110, 120]),
          !PresentationTraceMemory.isMonotonicGrowth([100, 110, 109, 120]),
          !PresentationTraceMemory.isMonotonicGrowth([100, 100, 100, 100])
    else { throw TraceAnalysisError.selfTest("plateau memory growth detection changed") }

    let validFamilyEvidence = try Data(contentsOf: fixtures.familyAcknowledgements)
    try Data("0|raster|raster\n".utf8).write(
        to: fixtures.familyAcknowledgements,
        options: .atomic
    )
    try expectFailure("partial natural-family coverage was accepted") {
        _ = try analyzer.analyze(
            pointsOfInterestURL: fixtures.points,
            hitchesURL: fixtures.hitches,
            hangsURL: fixtures.hangs,
            boundaryRSSURL: fixtures.boundaryRSS,
            continuousRSSURL: fixtures.continuousRSS,
            processCohortURL: fixtures.processCohort,
            familyAcknowledgementsURL: fixtures.familyAcknowledgements,
            svgCPUURL: fixtures.svgCPU,
            videoCPUURL: fixtures.videoCPU,
            budgetURL: budgetURL,
            corpusDirectory: fixtures.corpus,
            requestedTransitions: 20,
            continuousSampleIntervalMilliseconds: 15,
            reportedCommit: commit,
            currentCommit: commit,
            instrumentsVersion: "self-test"
        )
    }
    try validFamilyEvidence.write(to: fixtures.familyAcknowledgements, options: .atomic)

    var reorderedFamilyLines = String(decoding: validFamilyEvidence, as: UTF8.self)
        .split(whereSeparator: \.isNewline)
        .map(String.init)
    reorderedFamilyLines.swapAt(0, 1)
    try Data((reorderedFamilyLines.joined(separator: "\n") + "\n").utf8).write(
        to: fixtures.familyAcknowledgements,
        options: .atomic
    )
    try expectFailure("a reordered family bounce was accepted") {
        _ = try analyzer.analyze(
            pointsOfInterestURL: fixtures.points,
            hitchesURL: fixtures.hitches,
            hangsURL: fixtures.hangs,
            boundaryRSSURL: fixtures.boundaryRSS,
            continuousRSSURL: fixtures.continuousRSS,
            processCohortURL: fixtures.processCohort,
            familyAcknowledgementsURL: fixtures.familyAcknowledgements,
            svgCPUURL: fixtures.svgCPU,
            videoCPUURL: fixtures.videoCPU,
            budgetURL: budgetURL,
            corpusDirectory: fixtures.corpus,
            requestedTransitions: 20,
            continuousSampleIntervalMilliseconds: 15,
            reportedCommit: commit,
            currentCommit: commit,
            instrumentsVersion: "self-test"
        )
    }
    try validFamilyEvidence.write(to: fixtures.familyAcknowledgements, options: .atomic)

    var splitOrdinalMounts = receipt.familyCoverage.mounts
    guard let repeatedOrdinalIndex = splitOrdinalMounts.indices.last(where: {
        splitOrdinalMounts[$0].targetOrdinal == 1
    }) else { throw TraceAnalysisError.selfTest("family fixture lost ordinal 1") }
    splitOrdinalMounts[repeatedOrdinalIndex] = PresentationTraceFamilyMount(
        targetOrdinal: 1,
        expectedFamily: "alternate-family-1",
        actualFamily: "alternate-family-1"
    )
    try expectFailure("two family names for one ordinal were accepted") {
        try PresentationTraceFamilyCoverage(
            mounts: splitOrdinalMounts,
            counts: Dictionary(grouping: splitOrdinalMounts, by: \.actualFamily)
                .mapValues(\.count)
        ).validate(expectedTransitions: 20)
    }

    var mismatchedMounts = receipt.familyCoverage.mounts
    let firstMount = mismatchedMounts[0]
    mismatchedMounts[0] = PresentationTraceFamilyMount(
        targetOrdinal: firstMount.targetOrdinal,
        expectedFamily: firstMount.expectedFamily,
        actualFamily: "unexpected-family"
    )
    try expectFailure("an expected/actual family mismatch was accepted") {
        try PresentationTraceFamilyCoverage(
            mounts: mismatchedMounts,
            counts: Dictionary(grouping: mismatchedMounts, by: \.actualFamily)
                .mapValues(\.count)
        ).validate(expectedTransitions: 20)
    }

    let reusedFamilyMounts = receipt.familyCoverage.mounts.map { mount in
        guard mount.targetOrdinal == 2 else { return mount }
        return PresentationTraceFamilyMount(
            targetOrdinal: mount.targetOrdinal,
            expectedFamily: "family-1",
            actualFamily: "family-1"
        )
    }
    try expectFailure("one family name reused by two ordinals was accepted") {
        try PresentationTraceFamilyCoverage(
            mounts: reusedFamilyMounts,
            counts: Dictionary(grouping: reusedFamilyMounts, by: \.actualFamily)
                .mapValues(\.count)
        ).validate(expectedTransitions: 20)
    }

    let delayThreshold = receipt.memory.continuousSamples.count / 2
    let delayedContinuous = receipt.memory.continuousSamples.enumerated().map { index, sample in
        PresentationTraceResidentSample(
            uptimeNanoseconds: sample.uptimeNanoseconds
                + (index >= delayThreshold ? 200_000_000 : 0),
            residentBytes: sample.residentBytes,
            rootResidentBytes: sample.rootResidentBytes,
            candidateEngineResidentBytes: sample.candidateEngineResidentBytes,
            processIDs: sample.processIDs
        )
    }
    let delayedBoundaries = receipt.memory.exactMountBoundarySamples.map { boundary in
        let delayed = boundary.uptimeNanoseconds
            >= receipt.memory.continuousSamples[delayThreshold].uptimeNanoseconds
        return PresentationTraceResidentSample(
            uptimeNanoseconds: boundary.uptimeNanoseconds + (delayed ? 200_000_000 : 0),
            residentBytes: boundary.residentBytes,
            rootResidentBytes: boundary.rootResidentBytes,
            candidateEngineResidentBytes: boundary.candidateEngineResidentBytes,
            processIDs: boundary.processIDs
        )
    }
    let delayedGaps = PresentationTraceMemory.gapMilliseconds(delayedContinuous.filter {
        $0.uptimeNanoseconds >= delayedBoundaries[0].uptimeNanoseconds
            && $0.uptimeNanoseconds <= delayedBoundaries[delayedBoundaries.count - 1]
            .uptimeNanoseconds
    })
    let delayedMemory = PresentationTraceMemory(
        exactMountBoundarySamples: delayedBoundaries,
        continuousSamples: delayedContinuous,
        continuousSampleIntervalMilliseconds: 15,
        continuousMaximumGapMilliseconds: delayedGaps.max() ?? 0,
        continuousP95GapMilliseconds: PresentationTraceMemory.p95(delayedGaps),
        continuousMissedDeadlineCount: delayedGaps.count(where: { $0 > 30 }),
        baselineBytes: receipt.memory.baselineBytes,
        continuousPeakBytes: receipt.memory.continuousPeakBytes,
        finalBytes: receipt.memory.finalBytes,
        peakIncreaseBytes: receipt.memory.peakIncreaseBytes,
        finalIncreaseBytes: receipt.memory.finalIncreaseBytes,
        monotonicallyIncreasing: receipt.memory.monotonicallyIncreasing,
        processCohort: receipt.memory.processCohort
    )
    try expectFailure("a 200 ms continuous RSS sampling gap was accepted") {
        try delayedMemory.validate(expectedSampleCount: 21)
    }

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
