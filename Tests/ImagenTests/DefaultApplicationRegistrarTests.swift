import AppKit
@testable import Imagen
import Testing
import UniformTypeIdentifiers

@MainActor
struct DefaultApplicationRegistrarTests {
    @Test func assignsAndVerifiesEveryDeclaredAssociation() async throws {
        let applicationURL = try makeApplicationBundle()
        defer { try? FileManager.default.removeItem(at: applicationURL) }
        let workspace = RecordingDefaultApplicationWorkspace(applicationURL: applicationURL)
        let registrar = DefaultApplicationRegistrar(workspace: workspace)

        let receipt = try await registrar.makeDefault(applicationURL: applicationURL)

        #expect(workspace.contentTypeIdentifiers == DefaultFileAssociationPolicy.allContentTypeIdentifiers)
        #expect(workspace.filenameExtensions == DefaultFileAssociationPolicy.allExtensions)
        #expect(receipt == DefaultApplicationRegistrationReceipt(
            contentTypeCount: DefaultFileAssociationPolicy.allContentTypeIdentifiers.count,
            filenameExtensionCount: DefaultFileAssociationPolicy.allExtensions.count
        ))
    }

    @Test func rejectsAnUnrelatedApplicationBundle() async throws {
        let applicationURL = try makeApplicationBundle(identifier: "com.example.other")
        defer { try? FileManager.default.removeItem(at: applicationURL) }
        let workspace = RecordingDefaultApplicationWorkspace(applicationURL: applicationURL)

        await #expect(throws: (any Error).self) {
            try await DefaultApplicationRegistrar(workspace: workspace)
                .makeDefault(applicationURL: applicationURL)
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
            try await DefaultApplicationRegistrar(workspace: workspace)
                .makeDefault(applicationURL: expectedApplicationURL)
        }
    }

    private func makeApplicationBundle(
        identifier: String = "com.imagen.viewer"
    ) throws -> URL {
        let applicationURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Imagen-Registrar-Test-\(UUID().uuidString).app")
        let contentsURL = applicationURL.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": identifier,
            "CFBundleName": "Imagen",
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

@MainActor
private final class RecordingDefaultApplicationWorkspace: DefaultApplicationWorkspace {
    private(set) var contentTypeIdentifiers: Set<String> = []
    private(set) var filenameExtensions: Set<String> = []
    private let applicationURL: URL

    init(applicationURL: URL) {
        self.applicationURL = applicationURL
    }

    func setDefaultApplication(at _: URL, toOpen contentType: UTType) async throws {
        contentTypeIdentifiers.insert(contentType.identifier)
    }

    func setDefaultApplication(
        at _: URL,
        toOpenContentTypeOfFileAt fileURL: URL
    ) async throws {
        filenameExtensions.insert(fileURL.pathExtension)
    }

    func urlForApplication(toOpen _: UTType) -> URL? {
        applicationURL
    }

    func urlForApplication(toOpen _: URL) -> URL? {
        applicationURL
    }
}
