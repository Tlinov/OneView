import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing

@Suite(.serialized, .requiresDesktop)
@MainActor
struct OneViewRuntimeJourneyIntegrationTests {
    @Test func productionViewerAndAuxiliaryWindowsProduceSchemaFourEvidence() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-runtime-journey-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let networkProbe = try RuntimeNetworkProbeServer(directory: directory)
        defer { networkProbe.stop() }
        let output = directory.appendingPathComponent("receipt.json")
        let verification = try makeVerification(
            output: output,
            networkProbeURL: networkProbe.url
        )
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))
        let delegate = OneViewApplicationDelegate(runtimeVerification: verification)

        delegate.applicationWillFinishLaunching(
            Notification(name: NSApplication.willFinishLaunchingNotification)
        )
        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )
        defer { closeNewWindows(in: application, preserving: existingWindows) }

        let receipt = try await waitForReceipt(at: output)
        #expect(receipt["schemaVersion"] as? Int == 4)
        let stages = try #require(receipt["viewerStages"] as? [[String: Any]])
        #expect(stages.compactMap { $0["name"] as? String } == [
            "coldLoading", "coldFailure", "committed", "hotReplacementFailure",
        ])
        #expect(stages.compactMap { ($0["model"] as? [String: Any])?["state"] as? String } == [
            "empty", "failed", "presented", "presented",
        ])
        let windowTitles = [
            "runtime-cold-failure.png", "runtime-cold-failure.png",
            "runtime-committed.png", "runtime-committed.png",
        ]
        for (stage, title) in zip(stages, windowTitles) {
            let window = try #require(stage["windowAccessibility"] as? [String: Any])
            #expect(window["identifier"] as? String == "viewer.window")
            #expect((window["treeValues"] as? [String])?.contains(title) == true)
        }
        #expect(stages[2]["viewerContentSize"] as? NSDictionary
            == stages[3]["viewerContentSize"] as? NSDictionary)
        let svg = try #require(receipt["svgSecurity"] as? [String: Any])
        #expect(svg["fileName"] as? String == "runtime-interactive.svg")
        #expect((svg["model"] as? [String: Any])?["state"] as? String == "presented")
        #expect(svg["siblingStyle"] as? String == "rgb(17, 101, 203)")
        #expect(svg["authoredScript"] as? String == "executed")
        #expect(svg["interactionCount"] as? Int == 1)
        #expect(svg["networkControlResult"] as? String == "loaded")
        #expect(svg["networkResult"] as? String == "blocked")
        #expect(svg["topLevelProtocol"] as? String == "oneview-svg:")
        #expect(
            ((svg["windowAccessibility"] as? [String: Any])?["treeValues"] as? [String])?
                .contains("runtime-interactive.svg") == true
        )
        let tabs = try #require(receipt["settingsTabs"] as? [[String: Any]])
        #expect(tabs.compactMap { $0["name"] as? String } == ["viewing", "files"])
    }

    private func makeVerification(
        output: URL,
        networkProbeURL: URL
    ) throws -> OneViewRuntimeVerification {
        let requested = try OneViewRuntimeVerification.makeIfRequested(
            arguments: [OneViewRuntimeVerification.launchArgument],
            environment: [
                "ONEVIEW_RUNTIME_VERIFICATION": "1",
                "ONEVIEW_RUNTIME_VERIFICATION_OUTPUT": output.path,
                "ONEVIEW_RUNTIME_VERIFICATION_NETWORK_URL": networkProbeURL.absoluteString,
            ]
        )
        return try #require(requested)
    }

    private func waitForReceipt(at output: URL) async throws -> [String: Any] {
        let failure = URL(fileURLWithPath: output.path + ".error")
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(20))
        while !FileManager.default.fileExists(atPath: output.path), clock.now < deadline {
            if FileManager.default.fileExists(atPath: failure.path) {
                throw try RuntimeJourneyTestError.verificationFailed(
                    String(contentsOf: failure, encoding: .utf8)
                )
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard FileManager.default.fileExists(atPath: output.path) else {
            throw RuntimeJourneyTestError.timedOut
        }
        return try #require(JSONSerialization.jsonObject(
            with: Data(contentsOf: output)
        ) as? [String: Any])
    }

    private func closeNewWindows(
        in application: NSApplication,
        preserving identifiers: Set<ObjectIdentifier>
    ) {
        for window in application.windows where !identifiers.contains(ObjectIdentifier(window)) {
            window.orderOut(nil)
            window.close()
        }
    }
}

private enum RuntimeJourneyTestError: Error {
    case networkProbeFailed
    case verificationFailed(String)
    case timedOut
}

@MainActor
private final class RuntimeNetworkProbeServer {
    let url: URL
    private let process: Process

    init(directory: URL) throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let portFile = directory.appendingPathComponent("network-probe.port")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [
            root.appendingPathComponent("scripts/runtime-network-probe.py").path,
            portFile.path,
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()

        let deadline = Date().addingTimeInterval(3)
        var awaitingPort = !FileManager.default.fileExists(atPath: portFile.path)
            && process.isRunning && Date() < deadline
        while awaitingPort {
            Thread.sleep(forTimeInterval: 0.01)
            awaitingPort = !FileManager.default.fileExists(atPath: portFile.path)
                && process.isRunning && Date() < deadline
        }
        guard process.isRunning,
              let port = try Int(String(contentsOf: portFile, encoding: .utf8)
                  .trimmingCharacters(in: .whitespacesAndNewlines)),
              let url = URL(
                  string: "http://127.0.0.1:\(port)/oneview-runtime-network-probe"
              )
        else {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
            throw RuntimeJourneyTestError.networkProbeFailed
        }
        self.process = process
        self.url = url
    }

    func stop() {
        guard process.isRunning else { return }
        process.terminate()
        process.waitUntilExit()
    }
}
