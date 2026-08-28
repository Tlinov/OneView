import Foundation
import Testing

struct ReleaseSecurityContractTests {
    @Test func releaseManifestFixesTheAcceptedSVGSecurityBoundary() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let data = try Data(
            contentsOf: root.appendingPathComponent("Resources/ReleaseManifest.json")
        )
        let release = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let contract = try #require(release["svgSecurityContract"] as? [String: Any])

        #expect(contract["distributionBoundary"] as? String == "developerIDWithoutAppSandbox")
        #expect(contract["authoredJavaScriptPolicy"] as? String == "enabled")
        #expect(contract["networkRequestPolicy"] as? String == "blocked")
        #expect(contract["topLevelNavigationPolicy"] as? String == "isolatedDocumentOnly")
        #expect(contract["websiteDataStore"] as? String == "nonPersistent")
        #expect(contract["webKitBackgroundCompatibility"] as? String == "drawsBackgroundKVC")
        #expect(contract["reviewTriggers"] as? [String] == [
            "minimumSystemVersionChanged",
            "webKitSDKChanged",
            "appSandboxRequired",
            "authoredSVGJavaScriptPolicyChanged",
            "releaseTrustBoundaryChanged",
        ])
    }
}
