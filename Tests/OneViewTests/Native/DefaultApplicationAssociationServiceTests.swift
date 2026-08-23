import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing
import UniformTypeIdentifiers

@MainActor
struct DefaultAssociationServiceTests {
    @Test func assignsAndVerifiesEveryDeclaredAssociation() async throws {
        let applicationURL = try makeApplicationBundle()
        defer { try? FileManager.default.removeItem(at: applicationURL) }
        let workspace = RecordingDefaultApplicationWorkspace(applicationURL: applicationURL)
        let registrar = DefaultApplicationAssociationService(
            applicationURL: applicationURL,
            workspace: workspace
        )

        let receipt = try await registrar.makeDefault()

        #expect(
            workspace.contentTypeIdentifiers
                == DefaultFileAssociationPolicy.defaultContentTypeIdentifiers
        )
        #expect(workspace.filenameExtensions == DefaultFileAssociationPolicy.defaultExtensions)
        #expect(receipt == DefaultApplicationRegistrationReceipt(
            contentTypeCount: DefaultFileAssociationPolicy.defaultContentTypeIdentifiers.count,
            filenameExtensionCount: DefaultFileAssociationPolicy.defaultExtensions.count
        ))
    }

    @Test func waitsForLaunchServicesToPublishEveryRequestedHandler() async throws {
        let applicationURL = try makeApplicationBundle()
        let previousApplicationURL = try makeApplicationBundle(identifier: "com.example.previous")
        defer {
            try? FileManager.default.removeItem(at: applicationURL)
            try? FileManager.default.removeItem(at: previousApplicationURL)
        }
        let workspace = RecordingDefaultApplicationWorkspace(
            applicationURL: applicationURL,
            confirmationDelayInLookups: 3,
            pendingApplicationURL: previousApplicationURL
        )
        let registrar = DefaultApplicationAssociationService(
            applicationURL: applicationURL,
            workspace: workspace,
            confirmationTimeout: .seconds(1),
            confirmationPollInterval: .zero
        )

        _ = try await registrar.makeDefault()

        #expect(workspace.contentTypeLookupCounts.values.allSatisfy { $0 == 3 })
        #expect(workspace.filenameExtensionLookupCounts.values.allSatisfy { $0 == 3 })
    }

    @Test func keepsHTMLSupportedWithoutClaimingTheWebBrowserRole() {
        let alternateFormats = SupportedFormatsCatalog.shared.formats.filter {
            !$0.defaultAssociation
        }
        let alternateExtensions = Set(alternateFormats.map(\.extension))
        let alternateContentTypes = Set(alternateFormats.map(\.contentType))

        #expect(alternateExtensions == ["html"])
        #expect(DefaultFileAssociationPolicy.allExtensions.contains("html"))
        #expect(DefaultFileAssociationPolicy.textContentTypeIdentifiers.contains("public.text"))
        #expect(
            DefaultFileAssociationPolicy.defaultExtensions
                == DefaultFileAssociationPolicy.allExtensions.subtracting(alternateExtensions)
        )
        #expect(
            DefaultFileAssociationPolicy.defaultContentTypeIdentifiers
                == DefaultFileAssociationPolicy.allContentTypeIdentifiers
                .subtracting(alternateContentTypes)
        )
        #expect(
            !DefaultFileAssociationPolicy.associations(for: .text)
                .contains(.filenameExtension("html"))
        )
    }

    @Test func reportsSelectedPartialAndOtherCoveragePerCategory() async throws {
        let applicationURL = try makeApplicationBundle()
        defer { try? FileManager.default.removeItem(at: applicationURL) }
        let workspace = RecordingDefaultApplicationWorkspace(
            applicationURL: applicationURL,
            initiallySelectedContentTypes: ["com.adobe.pdf"],
            initiallySelectedExtensions: ["pdf", "png"]
        )
        let service = DefaultApplicationAssociationService(
            applicationURL: applicationURL,
            workspace: workspace
        )

        await service.refreshAll()

        #expect(service.categoryStates[.pdf]?.coverage == .selected)
        guard case let .partial(selected, total) = service.categoryStates[.images]?.coverage else {
            Issue.record("Expected a partial image association")
            return
        }
        #expect(selected == 1)
        #expect(total == DefaultFileAssociationPolicy.associations(for: .images).count)
        #expect(service.categoryStates[.video]?.coverage == .otherApplication)
        #expect(service.categoryStates[.text]?.coverage == .otherApplication)
    }

    @Test func categoryAssignmentTouchesOnlyThatCategory() async throws {
        let applicationURL = try makeApplicationBundle()
        defer { try? FileManager.default.removeItem(at: applicationURL) }
        let workspace = RecordingDefaultApplicationWorkspace(applicationURL: applicationURL)
        let service = DefaultApplicationAssociationService(
            applicationURL: applicationURL,
            workspace: workspace
        )

        await service.assign(.pdf)

        #expect(workspace.contentTypeIdentifiers == ["com.adobe.pdf"])
        #expect(workspace.filenameExtensions == ["pdf"])
        #expect(service.categoryStates[.pdf]?.coverage == .selected)
    }

    @Test func assignmentPublishesProgressAndAResultOnTheSameRow() async throws {
        let applicationURL = try makeApplicationBundle()
        defer { try? FileManager.default.removeItem(at: applicationURL) }
        let workspace = RecordingDefaultApplicationWorkspace(
            applicationURL: applicationURL,
            pausesFirstRequest: true
        )
        let service = DefaultApplicationAssociationService(
            applicationURL: applicationURL,
            workspace: workspace
        )

        let assignment = Task { await service.assign(.pdf) }
        try await waitUntil { workspace.hasPausedRequest }
        #expect(service.activeCategory == .pdf)
        #expect(service.categoryStates[.pdf]?.isAssigning == true)
        #expect(service.categoryStates[.images]?.isAssigning == false)

        await service.assign(.video)
        await service.refreshAll()
        #expect(service.activeCategory == .pdf)
        #expect(service.categoryStates[.video]?.isAssigning == false)
        #expect(workspace.filenameExtensions.isEmpty)

        workspace.releasePausedRequest()
        await assignment.value

        #expect(service.activeCategory == nil)
        #expect(service.categoryStates[.pdf]?.isAssigning == false)
        #expect(service.categoryStates[.pdf]?.coverage == .selected)
    }

    @Test func assignmentErrorStaysLocalAndTruthfullyRefreshesCoverage() async throws {
        let applicationURL = try makeApplicationBundle()
        defer { try? FileManager.default.removeItem(at: applicationURL) }
        let workspace = RecordingDefaultApplicationWorkspace(
            applicationURL: applicationURL,
            failingAssociation: "com.adobe.pdf"
        )
        let service = DefaultApplicationAssociationService(
            applicationURL: applicationURL,
            workspace: workspace
        )

        await service.assign(.pdf)

        #expect(service.categoryStates[.pdf]?.coverage == .otherApplication)
        #expect(service.categoryStates[.pdf]?.errorMessage?.contains("test failure") == true)
        #expect(service.categoryStates[.images]?.errorMessage == nil)
    }

    @Test func rejectsAnUnrelatedApplicationBundle() async throws {
        let applicationURL = try makeApplicationBundle(identifier: "com.example.other")
        defer { try? FileManager.default.removeItem(at: applicationURL) }
        let workspace = RecordingDefaultApplicationWorkspace(applicationURL: applicationURL)

        await #expect(throws: (any Error).self) {
            try await DefaultApplicationAssociationService(
                applicationURL: applicationURL,
                workspace: workspace
            ).makeDefault()
        }
        #expect(workspace.contentTypeIdentifiers.isEmpty)
        #expect(workspace.filenameExtensions.isEmpty)
    }

    @Test func rejectsAnotherCopyWithTheSameBundleIdentifier() async throws {
        let expectedApplicationURL = try makeApplicationBundle()
        let otherApplicationURL = try makeApplicationBundle()
        defer {
            try? FileManager.default.removeItem(at: expectedApplicationURL)
            try? FileManager.default.removeItem(at: otherApplicationURL)
        }
        let workspace = RecordingDefaultApplicationWorkspace(applicationURL: otherApplicationURL)

        await #expect(throws: (any Error).self) {
            try await DefaultApplicationAssociationService(
                applicationURL: expectedApplicationURL,
                workspace: workspace,
                confirmationTimeout: .zero
            )
            .makeDefault()
        }
    }

    private func makeApplicationBundle(
        identifier: String = "com.oneview.viewer"
    ) throws -> URL {
        let applicationURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneView-Registrar-Test-\(UUID().uuidString).app")
        let contentsURL = applicationURL.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": identifier,
            "CFBundleName": "OneView",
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

    private func waitUntil(
        timeout: Duration = .seconds(1),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
    }
}

@MainActor
private final class RecordingDefaultApplicationWorkspace: DefaultApplicationWorkspace {
    private(set) var contentTypeIdentifiers: Set<String> = []
    private(set) var filenameExtensions: Set<String> = []
    private(set) var contentTypeLookupCounts: [String: Int] = [:]
    private(set) var filenameExtensionLookupCounts: [String: Int] = [:]
    private let applicationURL: URL
    private let confirmationDelayInLookups: Int
    private let pendingApplicationURL: URL?
    private let failingAssociation: String?
    private let pausesFirstRequest: Bool
    private var didPauseRequest = false
    private var pausedRequestContinuation: CheckedContinuation<Void, Never>?

    var hasPausedRequest: Bool {
        pausedRequestContinuation != nil
    }

    init(
        applicationURL: URL,
        confirmationDelayInLookups: Int = 1,
        pendingApplicationURL: URL? = nil,
        initiallySelectedContentTypes: Set<String> = [],
        initiallySelectedExtensions: Set<String> = [],
        failingAssociation: String? = nil,
        pausesFirstRequest: Bool = false
    ) {
        precondition(confirmationDelayInLookups > 0)
        self.applicationURL = applicationURL
        self.confirmationDelayInLookups = confirmationDelayInLookups
        self.pendingApplicationURL = pendingApplicationURL
        contentTypeIdentifiers = initiallySelectedContentTypes
        filenameExtensions = initiallySelectedExtensions
        self.failingAssociation = failingAssociation
        self.pausesFirstRequest = pausesFirstRequest
    }

    func requestDefaultApplication(at _: URL, toOpen contentType: UTType) async throws {
        try failIfRequested(contentType.identifier)
        await pauseFirstRequestIfNeeded()
        contentTypeIdentifiers.insert(contentType.identifier)
    }

    func requestDefaultApplication(
        at _: URL,
        toOpenContentTypeOfFileAt fileURL: URL
    ) async throws {
        try failIfRequested(fileURL.pathExtension)
        await pauseFirstRequestIfNeeded()
        filenameExtensions.insert(fileURL.pathExtension)
    }

    func releasePausedRequest() {
        pausedRequestContinuation?.resume()
        pausedRequestContinuation = nil
    }

    func urlForApplication(toOpen contentType: UTType) -> URL? {
        delayedApplicationURL(
            for: contentType.identifier,
            requested: contentTypeIdentifiers,
            lookupCounts: &contentTypeLookupCounts
        )
    }

    func urlForApplication(toOpen url: URL) -> URL? {
        delayedApplicationURL(
            for: url.pathExtension,
            requested: filenameExtensions,
            lookupCounts: &filenameExtensionLookupCounts
        )
    }

    private func delayedApplicationURL(
        for association: String,
        requested: Set<String>,
        lookupCounts: inout [String: Int]
    ) -> URL? {
        guard requested.contains(association) else { return nil }
        lookupCounts[association, default: 0] += 1
        guard lookupCounts[association, default: 0] >= confirmationDelayInLookups else {
            return pendingApplicationURL
        }
        return applicationURL
    }

    private func failIfRequested(_ association: String) throws {
        guard association == failingAssociation else { return }
        throw RecordingWorkspaceError.testFailure
    }

    private func pauseFirstRequestIfNeeded() async {
        guard pausesFirstRequest, !didPauseRequest else { return }
        didPauseRequest = true
        await withCheckedContinuation { continuation in
            pausedRequestContinuation = continuation
        }
    }
}

private enum RecordingWorkspaceError: LocalizedError {
    case testFailure

    var errorDescription: String? {
        "test failure"
    }
}
