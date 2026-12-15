import CryptoKit
import Darwin
import Foundation

func runCommand() throws {
    let arguments = CommandLine.arguments
    if arguments.count == 2, arguments[1] == "--self-test" {
        try runSelfTest()
        print("Presentation trace analyzer self-test passed")
        return
    }
    if arguments.count == 6, arguments[1] == "--verify-receipt" {
        try verifyPresentationTraceReceipt(
            at: URL(fileURLWithPath: arguments[2]),
            budgetURL: URL(fileURLWithPath: arguments[3]),
            corpusDirectory: URL(fileURLWithPath: arguments[4], isDirectory: true),
            currentCommit: arguments[5]
        )
        print("Presentation trace receipt verified: \(arguments[2])")
        return
    }

    guard arguments.count == 17,
          let transitions = Int(arguments[13]),
          let sampleIntervalMilliseconds = UInt32(arguments[14])
    else {
        throw TraceAnalysisError.invalidArguments
    }
    let budgetURL = URL(fileURLWithPath: arguments[10])
    let currentCommit = try repositoryCommit(from: budgetURL.deletingLastPathComponent())
    let receipt = try PresentationTraceAnalyzer().analyze(
        pointsOfInterestURL: URL(fileURLWithPath: arguments[1]),
        hitchesURL: URL(fileURLWithPath: arguments[2]),
        hangsURL: URL(fileURLWithPath: arguments[3]),
        boundaryRSSURL: URL(fileURLWithPath: arguments[4]),
        continuousRSSURL: URL(fileURLWithPath: arguments[5]),
        processCohortURL: URL(fileURLWithPath: arguments[6]),
        familyAcknowledgementsURL: URL(fileURLWithPath: arguments[7]),
        svgCPUURL: URL(fileURLWithPath: arguments[8]),
        videoCPUURL: URL(fileURLWithPath: arguments[9]),
        budgetURL: budgetURL,
        corpusDirectory: URL(fileURLWithPath: arguments[11], isDirectory: true),
        requestedTransitions: transitions,
        continuousSampleIntervalMilliseconds: sampleIntervalMilliseconds,
        reportedCommit: arguments[15],
        currentCommit: currentCommit,
        instrumentsVersion: arguments[16]
    )
    let outputURL = URL(fileURLWithPath: arguments[12])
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
