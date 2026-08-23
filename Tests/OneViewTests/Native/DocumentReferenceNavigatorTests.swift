import AppKit
@testable import OneView
import Testing

@MainActor
struct DocumentReferenceNavigatorTests {
    @Test func usesTheSystemDefaultWhenItIsExternal() throws {
        let browser = try makeApplicationBundle(identifier: "com.example.browser")
        defer { try? FileManager.default.removeItem(at: browser) }
        let workspace = RecordingDocumentReferenceWorkspace(
            defaultApplication: browser,
            applications: [browser]
        )
        let reference = try #require(URL(string: "https://example.com"))

        DocumentReferenceNavigator(workspace: workspace).activate(reference, documentRoot: nil)

        #expect(workspace.openedNormally == [reference])
        #expect(workspace.openedWithApplication.isEmpty)
    }

    @Test func bypassesOneViewWhenItOwnsTheExternalURLScheme() throws {
        let oneview = try makeApplicationBundle(identifier: "com.oneview.viewer")
        let browser = try makeApplicationBundle(identifier: "com.example.browser")
        defer {
            try? FileManager.default.removeItem(at: oneview)
            try? FileManager.default.removeItem(at: browser)
        }
        let workspace = RecordingDocumentReferenceWorkspace(
            defaultApplication: oneview,
            applications: [oneview, browser]
        )
        let reference = try #require(URL(string: "https://example.com"))

        DocumentReferenceNavigator(workspace: workspace).activate(reference, documentRoot: nil)

        #expect(workspace.openedNormally.isEmpty)
        #expect(workspace.openedWithApplication == [
            TargetedReferenceOpen(reference: reference, application: browser),
        ])
    }

    @Test func neverLoopsAnExternalURLBackIntoOneView() throws {
        let oneview = try makeApplicationBundle(identifier: "com.oneview.viewer")
        defer { try? FileManager.default.removeItem(at: oneview) }
        let workspace = RecordingDocumentReferenceWorkspace(
            defaultApplication: oneview,
            applications: [oneview]
        )
        let reference = try #require(URL(string: "https://example.com"))

        DocumentReferenceNavigator(workspace: workspace).activate(reference, documentRoot: nil)

        #expect(workspace.openedNormally.isEmpty)
        #expect(workspace.openedWithApplication.isEmpty)
    }

    private func makeApplicationBundle(identifier: String) throws -> URL {
        let applicationURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneView-Reference-Test-\(UUID().uuidString).app")
        let contentsURL = applicationURL.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": identifier,
            "CFBundleName": identifier,
            "CFBundlePackageType": "APPL",
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
        try data.write(to: contentsURL.appendingPathComponent("Info.plist"))
        return applicationURL
    }
}

private struct TargetedReferenceOpen: Equatable {
    let reference: URL
    let application: URL
}

@MainActor
private final class RecordingDocumentReferenceWorkspace: ExternalReferenceWorkspace {
    private let defaultApplication: URL?
    private let applications: [URL]
    private(set) var openedNormally: [URL] = []
    private(set) var openedWithApplication: [TargetedReferenceOpen] = []
    private(set) var revealed: [URL] = []

    init(defaultApplication: URL?, applications: [URL]) {
        self.defaultApplication = defaultApplication
        self.applications = applications
    }

    func defaultApplicationURL(for _: URL) -> URL? {
        defaultApplication
    }

    func applicationURLs(for _: URL) -> [URL] {
        applications
    }

    func openReference(_ referenceURL: URL) {
        openedNormally.append(referenceURL)
    }

    func openReference(_ referenceURL: URL, withApplicationAt applicationURL: URL) {
        openedWithApplication.append(TargetedReferenceOpen(
            reference: referenceURL,
            application: applicationURL
        ))
    }

    func revealReference(_ referenceURL: URL) {
        revealed.append(referenceURL)
    }
}
