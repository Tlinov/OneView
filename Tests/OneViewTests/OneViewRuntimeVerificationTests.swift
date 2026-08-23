import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing

struct OneViewRuntimeVerificationTests {
    @MainActor
    @Test func launchIntentRequiresTheArgumentEnvironmentAndOutputTogether() throws {
        #expect(try OneViewRuntimeVerification.makeIfRequested(
            arguments: [],
            environment: [:]
        ) == nil)
        #expect(throws: Error.self) {
            try OneViewRuntimeVerification.makeIfRequested(
                arguments: [OneViewRuntimeVerification.launchArgument],
                environment: [:]
            )
        }
        #expect(throws: Error.self) {
            try OneViewRuntimeVerification.makeIfRequested(
                arguments: [],
                environment: ["ONEVIEW_RUNTIME_VERIFICATION": "1"]
            )
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-runtime-intent-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let verification = try OneViewRuntimeVerification.makeIfRequested(
            arguments: [OneViewRuntimeVerification.launchArgument],
            environment: [
                "ONEVIEW_RUNTIME_VERIFICATION": "1",
                "ONEVIEW_RUNTIME_VERIFICATION_OUTPUT": directory
                    .appendingPathComponent("receipt.json").path,
            ]
        )
        #expect(verification != nil)
        #expect(OneViewRuntimeVerification.applicationArguments(
            removingLaunchIntentFrom: [
                OneViewRuntimeVerification.launchArgument,
                "--presentation-trace",
            ]
        ) == ["--presentation-trace"])
    }
}
