import Darwin
import Foundation

private struct MountedPresentationExpectation: Equatable {
    let targetOrdinal: Int
    let family: PresentationTraceWireProtocol.Family

    init?(targetOrdinal: Int) {
        guard PresentationTraceWireProtocol.Family.allCases.indices.contains(targetOrdinal) else {
            return nil
        }
        self.targetOrdinal = targetOrdinal
        family = PresentationTraceWireProtocol.Family.allCases[targetOrdinal]
    }

    func receipt(actualFamily: PresentationTraceWireProtocol.Family) -> String {
        "\(targetOrdinal)|\(family.rawValue)|\(actualFamily.rawValue)"
    }
}

@main
struct OneViewPresentationTraceClient {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--self-test"] {
            runSelfTest()
            return
        }
        if arguments.count == 2, arguments[0] == "--self-test-server" {
            runSelfTestServer(namespace: arguments[1])
            return
        }
        guard arguments.count >= 2,
              let namespace = PresentationTraceWireProtocol.canonicalNamespace(arguments[0]),
              let command = PresentationTraceWireProtocol.Command(rawValue: arguments[1])
        else {
            usage()
        }
        let expectation: MountedPresentationExpectation?
        switch command {
        case .ready, .pause, .beginMeasurement, .endMeasurement:
            guard (2 ... 3).contains(arguments.count) else { usage() }
            expectation = nil
        case .next, .previous:
            guard arguments.count == 4,
                  let targetOrdinal = Int(arguments[3]),
                  let exactExpectation = MountedPresentationExpectation(
                      targetOrdinal: targetOrdinal
                  )
            else { usage() }
            expectation = exactExpectation
        }
        let timeout = arguments.count >= 3 ? Double(arguments[2]) : 15
        guard let timeout, timeout >= 0.1, timeout <= 120 else {
            fail("timeout must be between 0.1 and 120 seconds", code: 64)
        }

        let request = PresentationTraceWireProtocol.Request(id: UUID(), command: command)
        let response = waitForResponse(to: request, namespace: namespace, timeout: timeout)
        let receivedAt = DispatchTime.now().uptimeNanoseconds
        guard let response else {
            fail("OneView trace command timed out: \(command.rawValue)", code: 70)
        }
        switch response.acknowledgement {
        case .mounted:
            guard let family = response.family else {
                fail("A mounted trace response is missing its presentation family", code: 65)
            }
            if let expectation {
                writeOutput(expectation.receipt(actualFamily: family))
                guard family == expectation.family else {
                    fail(
                        "OneView mounted \(family.rawValue) at target "
                            + "\(expectation.targetOrdinal); expected "
                            + expectation.family.rawValue,
                        code: 65
                    )
                }
            } else {
                writeOutput("mounted|\(family.rawValue)")
            }
        case .applied:
            print(response.acknowledgement.rawValue)
        case .busy, .unavailable:
            fail(
                "OneView trace command \(command.rawValue) was "
                    + response.acknowledgement.rawValue,
                code: 75
            )
        }
        if let path = ProcessInfo.processInfo.environment["ONEVIEW_TRACE_RSS_ACKS"],
           command == .beginMeasurement || expectation != nil
        {
            appendBoundary(receivedAt, to: path)
        }
    }

    private static func appendBoundary(_ uptime: UInt64, to path: String) {
        do {
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("\(uptime)\n".utf8))
        } catch {
            fail("Cannot record the RSS boundary. \(error)", code: 70)
        }
    }

    private static func waitForResponse(
        to request: PresentationTraceWireProtocol.Request,
        namespace: String,
        timeout: TimeInterval
    ) -> PresentationTraceWireProtocol.Response? {
        let deadline = Date().addingTimeInterval(timeout)
        var endpoints: PresentationTraceNamedPipe.ClientEndpoints?
        while endpoints == nil, Date() < deadline {
            endpoints = try? PresentationTraceNamedPipe.openClient(namespace: namespace)
            if endpoints == nil { Thread.sleep(forTimeInterval: 0.05) }
        }
        guard let endpoints else { return nil }
        defer {
            Darwin.close(endpoints.commands)
            Darwin.close(endpoints.acknowledgements)
        }
        do {
            try PresentationTraceNamedPipe.writeLine(
                PresentationTraceWireProtocol.encode(request),
                to: endpoints.commands
            )
            while Date() < deadline {
                let remainingMilliseconds = max(
                    1,
                    Int32(deadline.timeIntervalSinceNow * 1000)
                )
                guard try PresentationTraceNamedPipe.waitUntilReadable(
                    endpoints.acknowledgements,
                    timeoutMilliseconds: remainingMilliseconds
                ) else { return nil }
                guard let response = try PresentationTraceWireProtocol.decodeResponse(
                    PresentationTraceNamedPipe.readLine(from: endpoints.acknowledgements)
                ), response.requestID == request.id else { continue }
                return response
            }
            return nil
        } catch {
            return nil
        }
    }

    private static func runSelfTest() {
        let namespace = "8f5a79fc-a792-4eed-9f6d-29f84f0cc42d"
        precondition(PresentationTraceWireProtocol.canonicalNamespace(namespace) == namespace)
        precondition(PresentationTraceWireProtocol.canonicalNamespace("shared") == nil)

        let request = PresentationTraceWireProtocol.Request(
            id: UUID(uuidString: "e41b9539-ce80-4eb8-a4ae-d2a3bb7082d7")!,
            command: .next
        )
        precondition(
            PresentationTraceWireProtocol.decodeRequest(
                PresentationTraceWireProtocol.encode(request)
            ) == request
        )
        precondition(PresentationTraceWireProtocol.decodeRequest("v1|next|not-a-uuid") == nil)

        let response = PresentationTraceWireProtocol.Response(
            requestID: request.id,
            acknowledgement: .mounted,
            family: .svg
        )
        precondition(
            PresentationTraceWireProtocol.decodeResponse(
                PresentationTraceWireProtocol.encode(response)
            ) == response
        )
        precondition(PresentationTraceWireProtocol.decodeResponse(
            "v2|\(request.id.uuidString.lowercased())|mounted|-"
        ) == nil)
        for (targetOrdinal, family) in PresentationTraceWireProtocol.Family.allCases.enumerated() {
            let expectation = MountedPresentationExpectation(
                targetOrdinal: targetOrdinal
            )
            precondition(
                expectation?.receipt(actualFamily: family)
                    == "\(targetOrdinal)|\(family.rawValue)|\(family.rawValue)"
            )
        }
        precondition(MountedPresentationExpectation(targetOrdinal: -1) == nil)
        precondition(MountedPresentationExpectation(targetOrdinal: 6) == nil)
        let configuration: PresentationTraceLaunchConfiguration?
        do {
            configuration = try PresentationTraceLaunchConfiguration.parse(arguments: [
                PresentationTraceWireProtocol.channelArgument,
                namespace,
                PresentationTraceWireProtocol.fileArgument,
                "/tmp/oneview-trace.png",
            ])
        } catch {
            preconditionFailure("valid trace launch configuration failed: \(error)")
        }
        precondition(
            configuration == PresentationTraceLaunchConfiguration(
                namespace: namespace,
                files: [URL(fileURLWithPath: "/tmp/oneview-trace.png")]
            )
        )
        let marks = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        precondition(FileManager.default.createFile(atPath: marks.path, contents: nil))
        defer { try? FileManager.default.removeItem(at: marks) }
        appendBoundary(123, to: marks.path)
        appendBoundary(456, to: marks.path)
        precondition((try? String(contentsOf: marks, encoding: .utf8)) == "123\n456\n")
        verifyNamedPipeRoundTrip(namespace: UUID().uuidString.lowercased())
        print("presentation trace client self-test passed")
    }

    private static func verifyNamedPipeRoundTrip(namespace: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        process.arguments = ["--self-test-server", namespace]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.standardError
        do {
            try process.run()
        } catch {
            preconditionFailure("trace self-test process failed: \(error)")
        }
        let request = PresentationTraceWireProtocol.Request(id: UUID(), command: .pause)
        let response = waitForResponse(to: request, namespace: namespace, timeout: 5)
        let processDeadline = Date().addingTimeInterval(0.5)
        while process.isRunning, Date() < processDeadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        precondition(response?.acknowledgement == .applied, "named-pipe IPC is unavailable")
    }

    private static func runSelfTestServer(namespace: String) {
        let endpoints: PresentationTraceNamedPipe.ServerEndpoints
        do {
            endpoints = try PresentationTraceNamedPipe.makeEndpoints(namespace: namespace)
        } catch {
            fail("self-test listener failed: \(error)", code: 70)
        }
        defer {
            Darwin.close(endpoints.commands)
            Darwin.close(endpoints.acknowledgements)
            unlink(endpoints.paths.commands)
            unlink(endpoints.paths.acknowledgements)
        }
        do {
            guard try PresentationTraceNamedPipe.waitUntilReadable(
                endpoints.commands,
                timeoutMilliseconds: 5000
            ) else { fail("self-test server timed out", code: 70) }
            let payload = try PresentationTraceNamedPipe.readLine(from: endpoints.commands)
            guard let request = PresentationTraceWireProtocol.decodeRequest(payload) else {
                fail("self-test server received an invalid request", code: 65)
            }
            try PresentationTraceNamedPipe.writeLine(
                PresentationTraceWireProtocol.encode(.init(
                    requestID: request.id,
                    acknowledgement: .applied
                )),
                to: endpoints.acknowledgements
            )
        } catch {
            fail("self-test server failed: \(error)", code: 70)
        }
    }

    private static func fail(_ message: String, code: Int32) -> Never {
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        Foundation.exit(code)
    }

    private static func usage() -> Never {
        fail(
            "usage: oneview-presentation-trace-client "
                + "NAMESPACE {ready|pause|beginMeasurement|endMeasurement} "
                + "[TIMEOUT_SECONDS] | "
                + "NAMESPACE {next|previous} TIMEOUT_SECONDS "
                + "TARGET_ORDINAL",
            code: 64
        )
    }

    private static func writeOutput(_ line: String) {
        FileHandle.standardOutput.write(Data("\(line)\n".utf8))
    }
}
