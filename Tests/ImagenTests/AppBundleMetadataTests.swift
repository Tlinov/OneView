import Foundation
import Testing

struct AppBundleMetadataTests {
    @Test func finderRecognizesStandaloneMermaidDocuments() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        let plist = try #require(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        let declarations = try #require(plist["UTExportedTypeDeclarations"] as? [[String: Any]])
        let mermaid = try #require(declarations.first {
            $0["UTTypeIdentifier"] as? String == "com.imagen.mermaid"
        })
        let tags = try #require(mermaid["UTTypeTagSpecification"] as? [String: Any])
        let extensions = try #require(tags["public.filename-extension"] as? [String])
        let documentTypes = try #require(plist["CFBundleDocumentTypes"] as? [[String: Any]])

        #expect(Set(extensions) == ["mmd", "mermaid"])
        #expect(documentTypes.contains {
            ($0["LSItemContentTypes"] as? [String])?.contains("com.imagen.mermaid") == true
        })
    }
}
