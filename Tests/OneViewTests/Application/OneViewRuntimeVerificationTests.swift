import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

struct OneViewRuntimeVerificationTests {
    @MainActor
    @Test func attributedAccessibilityTextIsReadBeforeTheStringBridge() {
        let element = AttributedAccessibilityFixture()
        #expect(OneViewRuntimeVerification.accessibilityText(
            element, selector: #selector(AttributedAccessibilityFixture.formattedTitle)
        ) == "Форматированный заголовок")
        #expect(OneViewRuntimeVerification.accessibilityText(
            element, selector: NSSelectorFromString("unavailableAttribute")
        ) == nil)
    }

    @MainActor
    @Test func launchIntentRequiresOutputAndTheExactLoopbackProbe() throws {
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
        let output = directory.appendingPathComponent("receipt.json").path
        #expect(throws: Error.self) {
            try OneViewRuntimeVerification.makeIfRequested(
                arguments: [OneViewRuntimeVerification.launchArgument],
                environment: [
                    "ONEVIEW_RUNTIME_VERIFICATION": "1",
                    "ONEVIEW_RUNTIME_VERIFICATION_OUTPUT": output,
                ]
            )
        }
        let verification = try OneViewRuntimeVerification.makeIfRequested(
            arguments: [OneViewRuntimeVerification.launchArgument],
            environment: [
                "ONEVIEW_RUNTIME_VERIFICATION": "1",
                "ONEVIEW_RUNTIME_VERIFICATION_OUTPUT": output,
                "ONEVIEW_RUNTIME_VERIFICATION_NETWORK_URL":
                    "http://127.0.0.1:12345/oneview-runtime-network-probe",
            ]
        )
        #expect(verification != nil)
        #expect(throws: Error.self) {
            try OneViewRuntimeVerification.makeIfRequested(
                arguments: [OneViewRuntimeVerification.launchArgument],
                environment: [
                    "ONEVIEW_RUNTIME_VERIFICATION": "1",
                    "ONEVIEW_RUNTIME_VERIFICATION_OUTPUT": output,
                    "ONEVIEW_RUNTIME_VERIFICATION_NETWORK_URL":
                        "https://example.com/oneview-runtime-network-probe",
                ]
            )
        }
        #expect(OneViewRuntimeVerification.applicationArguments(
            removingLaunchIntentFrom: [
                OneViewRuntimeVerification.launchArgument,
                "--presentation-trace",
            ]
        ) == ["--presentation-trace"])
    }
}

private final class AttributedAccessibilityFixture: NSObject {
    @objc func formattedTitle() -> NSAttributedString {
        NSAttributedString(string: "Форматированный заголовок")
    }
}
