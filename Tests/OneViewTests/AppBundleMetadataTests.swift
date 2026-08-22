import Foundation
@testable import OneView
import Testing

struct AppBundleMetadataTests {
    @Test func productIdentityIsOneViewAcrossTheBundleContract() throws {
        let plist = try infoPlist()

        #expect(plist["CFBundleDisplayName"] as? String == "OneView")
        #expect(plist["CFBundleName"] as? String == "OneView")
        #expect(plist["CFBundleExecutable"] as? String == "OneView")
        #expect(
            plist["CFBundleIdentifier"] as? String
                == OneViewApplicationIdentity.bundleIdentifier
        )
        #expect(plist["CFBundleIconFile"] as? String == "AppIcon")
    }

    @Test func launchServicesContractMatchesRuntimeFormatPolicy() throws {
        let plist = try infoPlist()
        let documentTypes = try #require(plist["CFBundleDocumentTypes"] as? [[String: Any]])
        let mediaTypes = documentTypes.filter { $0["CFBundleTypeRole"] as? String == "Viewer" }
        let textTypes = documentTypes.filter { $0["CFBundleTypeRole"] as? String == "Editor" }

        #expect(documentTypes.allSatisfy { $0["LSHandlerRank"] as? String == "Default" })
        #expect(contentTypes(in: mediaTypes) == DefaultFileAssociationPolicy.mediaContentTypeIdentifiers)
        #expect(contentTypes(in: textTypes) == DefaultFileAssociationPolicy.textContentTypeIdentifiers)
        #expect(filenameExtensions(in: mediaTypes) == DefaultFileAssociationPolicy.mediaExtensions)
        #expect(filenameExtensions(in: textTypes) == DefaultFileAssociationPolicy.textExtensions)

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
        let plist = try infoPlist()
        let declarations = try #require(plist["UTExportedTypeDeclarations"] as? [[String: Any]])
        let mermaid = try #require(declarations.first {
            $0["UTTypeIdentifier"] as? String == "com.oneview.mermaid"
        })
        let tags = try #require(mermaid["UTTypeTagSpecification"] as? [String: Any])
        let extensions = try #require(tags["public.filename-extension"] as? [String])
        let documentTypes = try #require(plist["CFBundleDocumentTypes"] as? [[String: Any]])

        #expect(Set(extensions) == ["mmd", "mermaid"])
        #expect(documentTypes.contains {
            ($0["LSItemContentTypes"] as? [String])?.contains("com.oneview.mermaid") == true
        })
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

    private func contentTypes(in documentTypes: [[String: Any]]) -> Set<String> {
        Set(documentTypes.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] })
    }

    private func filenameExtensions(in documentTypes: [[String: Any]]) -> Set<String> {
        Set(documentTypes.flatMap { $0["CFBundleTypeExtensions"] as? [String] ?? [] })
    }
}
