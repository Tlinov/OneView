import Darwin
import Foundation

func run() throws {
    let arguments = CommandLine.arguments
    if arguments.count == 2, arguments[1] == "--self-test" {
        try runSelfTest()
        return
    }
    if arguments.count == 3, arguments[1] == "--write-baseline" {
        try writeBaseline(to: arguments[2])
        return
    }
    if arguments.count == 5, arguments[1] == "--capture-cohort" {
        guard let rootPID = pid_t(arguments[2]) else {
            throw PresentationProcessSamplerError.invalidArguments
        }
        try captureCohort(
            rootPID: rootPID,
            baselinePath: arguments[3],
            outputPath: arguments[4]
        )
        return
    }
    if arguments.count == 5, arguments[1] == "--append-next-rss" {
        try appendNextResidentSample(arguments: arguments)
        return
    }
    if arguments.count == 10, arguments[1] == "--continuous-rss" {
        try runContinuousResidentMeasurement(arguments: arguments)
        return
    }
    try runIdleMeasurement(arguments: arguments)
}

do {
    try run()
} catch {
    FileHandle.standardError.write(Data(
        "Presentation process sampling failed: \(error.localizedDescription)\n".utf8
    ))
    exit(1)
}
