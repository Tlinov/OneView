import Foundation
@testable import OneView
import Testing

struct AppBundleMetadataTests {
    @Test func productIdentityIsOneViewAcrossTheBundleContract() throws {
        let plist = try infoPlist()
        let release = try releaseManifest()

        #expect(plist["CFBundleDisplayName"] as? String == "OneView")
        #expect(plist["CFBundleName"] as? String == "OneView")
        #expect(plist["CFBundleExecutable"] as? String == "OneView")
        #expect(
            plist["CFBundleIdentifier"] as? String
                == OneViewApplicationIdentity.bundleIdentifier
        )
        #expect(plist["CFBundleIconFile"] as? String == "AppIcon")
        #expect(plist["CFBundleDevelopmentRegion"] as? String == "en")
        #expect(plist["CFBundleShortVersionString"] == nil)
        #expect(plist["CFBundleVersion"] == nil)
        #expect(plist["LSMinimumSystemVersion"] == nil)
        #expect(plist["CFBundleDocumentTypes"] == nil)
        #expect(plist["UTExportedTypeDeclarations"] == nil)
        #expect(release["marketingVersion"] as? String == "1.0.0")
        #expect(release["buildNumber"] as? Int == 2)
        #expect(release["schemaVersion"] as? Int == 2)
        #expect(release["releaseTag"] as? String == "v1.0.0")
        #expect(release["releaseRole"] as? String == "stable")
        let predecessor = try #require(release["requiredPredecessor"] as? [String: Any])
        #expect(predecessor["tag"] as? String == "v0.9.0-bootstrap.1")
        #expect(predecessor["releaseRole"] as? String == "bootstrapPredecessor")
        #expect(predecessor["marketingVersion"] as? String == "0.9.0")
        #expect(predecessor["buildNumber"] as? Int == 1)
        if let archiveSHA256 = predecessor["archiveSHA256"] as? String {
            #expect(archiveSHA256.count == 64)
            #expect(archiveSHA256.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        }
        #expect(release["minimumSystemVersion"] as? String == "26.0")
    }

    @Test func launchServicesContractMatchesRuntimeFormatPolicy() {
        let definitions = SupportedFormatsCatalog.shared.formats
        let mediaExtensions = Set(definitions.filter { $0.category != .text }.map(\.extension))
        let textExtensions = Set(definitions.filter { $0.category == .text }.map(\.extension))
        let defaultExtensions = Set(definitions.lazy
            .filter(\.defaultAssociation)
            .map(\.extension))

        #expect(mediaExtensions == DefaultFileAssociationPolicy.mediaExtensions)
        #expect(textExtensions == DefaultFileAssociationPolicy.textExtensions)
        #expect(defaultExtensions == DefaultFileAssociationPolicy.defaultExtensions)
        #expect(!DefaultFileAssociationPolicy.defaultExtensions.contains("html"))

        for ext in DefaultFileAssociationPolicy.mediaExtensions {
            let kind = MediaFormatPolicy.kind(for: URL(fileURLWithPath: "/tmp/document.\(ext)"))
            #expect(kind == .image || kind == .video)
        }
        for ext in DefaultFileAssociationPolicy.textExtensions {
            let kind = MediaFormatPolicy.kind(for: URL(fileURLWithPath: "/tmp/document.\(ext)"))
            guard case .text = kind else {
                Issue.record(".\(ext) is declared as text but resolves to \(String(describing: kind))")
                continue
            }
        }
    }

    @Test func finderRecognizesStandaloneMermaidDocuments() throws {
        let mermaid = try #require(SupportedFormatsCatalog.shared.exportedTypes.first {
            $0.identifier == "com.oneview.mermaid"
        })

        #expect(Set(mermaid.extensions) == ["mmd", "mermaid"])
        #expect(SupportedFormatsCatalog.shared.formats.contains {
            $0.contentType == mermaid.identifier && $0.defaultAssociation
        })
    }

    @Test func packagedResourcesStayInsideTheSignedContentsDirectory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneView-resource-bundle-\(UUID().uuidString)")
        let application = root.appendingPathComponent("Host.app")
        let contents = application.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        let oneViewBundle = resources.appendingPathComponent("OneView_OneView.bundle")
        defer { try? FileManager.default.removeItem(at: root) }

        try FileManager.default.createDirectory(
            at: oneViewBundle.appendingPathComponent("DocumentRenderer"),
            withIntermediateDirectories: true
        )
        try Data("{}".utf8).write(
            to: oneViewBundle.appendingPathComponent("SupportedFormats.json")
        )
        try Data("{}".utf8).write(
            to: oneViewBundle.appendingPathComponent("ReleasePerformanceBudgets.json")
        )
        let plist: [String: Any] = [
            "CFBundleIdentifier": "test.oneview.resource-host",
            "CFBundleName": "Host",
            "CFBundlePackageType": "APPL",
        ]
        try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        ).write(to: contents.appendingPathComponent("Info.plist"))

        let applicationBundle = try #require(Bundle(url: application))
        let resolved = try #require(
            OneViewResourceBundle.packagedBundle(in: applicationBundle)
        )
        #expect(
            resolved.bundleURL.resolvingSymlinksInPath().standardizedFileURL
                == oneViewBundle.resolvingSymlinksInPath().standardizedFileURL
        )
        #expect(!resolved.bundleURL.path.hasPrefix(application.path + "/OneView_OneView.bundle"))
    }

    @Test func generatedLaunchServicesMetadataExactlyMatchesTheRuntimeCatalog() throws {
        let plist = try generatedInfoPlist()
        let documentTypes = try #require(
            plist["CFBundleDocumentTypes"] as? [[String: Any]]
        )
        let formats = SupportedFormatsCatalog.shared.formats
        let declaredExtensions = documentTypes.flatMap {
            $0["CFBundleTypeExtensions"] as? [String] ?? []
        }

        #expect(declaredExtensions.count == Set(declaredExtensions).count)
        #expect(Set(declaredExtensions) == SupportedFormatsCatalog.allExtensions)

        for format in formats {
            let declaration = try #require(documentTypes.first { entry in
                (entry["CFBundleTypeExtensions"] as? [String])?.contains(format.extension)
                    == true
            })
            #expect(declaration["CFBundleTypeRole"] as? String == format.launchServicesRole)
            #expect(
                declaration["LSHandlerRank"] as? String
                    == (format.defaultAssociation ? "Default" : "Alternate")
            )
            let contentTypes = Set(declaration["LSItemContentTypes"] as? [String] ?? [])
            let safelyClaimed = SupportedFormatsCatalog
                .defaultAssociationContentTypeIdentifiers
                .contains(format.contentType)
            #expect(contentTypes.contains(format.contentType) == safelyClaimed)
        }

        let htmlDeclaration = try #require(documentTypes.first { entry in
            (entry["CFBundleTypeExtensions"] as? [String]) == ["html"]
        })
        #expect(htmlDeclaration["LSHandlerRank"] as? String == "Alternate")
        #expect(htmlDeclaration["LSItemContentTypes"] == nil)

        let exported = try #require(
            plist["UTExportedTypeDeclarations"] as? [[String: Any]]
        )
        #expect(exported.count == SupportedFormatsCatalog.shared.exportedTypes.count)
        for definition in SupportedFormatsCatalog.shared.exportedTypes {
            let declaration = try #require(exported.first {
                $0["UTTypeIdentifier"] as? String == definition.identifier
            })
            let tags = try #require(
                declaration["UTTypeTagSpecification"] as? [String: Any]
            )
            #expect(
                Set(tags["public.filename-extension"] as? [String] ?? [])
                    == Set(definition.extensions)
            )
            #expect(tags["public.mime-type"] as? String == definition.mimeType)
        }
    }

    private func infoPlist() throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        return try #require(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
    }

    private func releaseManifest() throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/ReleaseManifest.json"))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func generatedInfoPlist() throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneView-Info-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: output) }
        let process = Process()
        let diagnostics = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
        process.arguments = [
            root.appendingPathComponent("scripts/generate-info-plist.swift").path,
            root.appendingPathComponent("Resources/Info.plist").path,
            root.appendingPathComponent(
                "Sources/OneView/Resources/SupportedFormats.json"
            ).path,
            output.path,
        ]
        process.standardError = diagnostics
        try process.run()
        process.waitUntilExit()
        let diagnostic = String(
            data: diagnostics.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        ) ?? ""
        #expect(process.terminationStatus == 0, Comment(rawValue: diagnostic))
        let data = try Data(contentsOf: output)
        return try #require(
            PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any]
        )
    }
}
