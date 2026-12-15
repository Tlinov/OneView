import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing

struct SupportedFormatsCatalogTests {
    @Test func bundledCatalogIsTheCompleteRuntimeAndAssociationOwner() {
        let manifest = SupportedFormatsCatalog.shared
        let extensions = Set(manifest.formats.map(\.extension))

        #expect(manifest.schemaVersion == 2)
        #expect(manifest.categories.map(\.category) == [.images, .pdf, .video, .text])
        for category in manifest.categories {
            #expect(
                category.displayNameKey
                    == SupportedFormatsCatalog.displayNameKey(for: category.category)
            )
        }
        #expect(extensions.count == manifest.formats.count)
        #expect(extensions == SupportedFormatsCatalog.allExtensions)
        #expect(extensions == DefaultFileAssociationPolicy.allExtensions)
        #expect(MediaFormatPolicy.explicitImageExtensions.contains("svg"))
        #expect(MediaFormatPolicy.explicitImageExtensions.contains("pdf"))
        #expect(MediaFormatPolicy.explicitVideoExtensions.contains("mov"))
        #expect(TextDocumentFormat.explicitFilenameExtensions.contains("swift"))
        #expect(TextDocumentFormat.explicitFilenameExtensions.isSuperset(of: ["tex", "ltx", "bib", "sty", "cls"]))
        #expect(TextDocumentFormat.detectExplicit(filenameExtension: "tex") == .source(.latex))
        #expect(TextDocumentFormat.detectExplicit(filenameExtension: "bib") == .source(.bibtex))
        #expect(TextDocumentSyntax.latex.wrapsLines)
        #expect(TextDocumentSyntax.bibtex.wrapsLines)

        for format in manifest.formats {
            let url = URL(fileURLWithPath: "/tmp/file.\(format.extension)")
            let expectedCategory: FileCategory = switch format.category {
            case .images: .images
            case .pdf: .pdf
            case .video: .video
            case .text: .text
            }
            #expect(MediaFormatPolicy.category(for: url) == expectedCategory)
            switch format.category {
            case .images, .pdf:
                #expect(MediaFormatPolicy.kind(for: url) == .image)
            case .video:
                #expect(MediaFormatPolicy.kind(for: url) == .video)
            case .text:
                guard case .text = MediaFormatPolicy.kind(for: url) else {
                    Issue.record("Manifest text format .\(format.extension) has no text runtime")
                    continue
                }
            }
        }

        let undeclaredSystemText = URL(fileURLWithPath: "/tmp/document.rtf")
        #expect(SupportedFormatsCatalog.definition(for: "rtf") == nil)
        #expect(TextDocumentFormat.detect(undeclaredSystemText) == nil)
        #expect(MediaFormatPolicy.kind(for: undeclaredSystemText) == nil)
    }

    @Test func packageCatalogUsesTheExactResourceRoot() throws {
        let exactURL = SupportedFormatsCatalog.bundledResourceURL
        #expect(FileManager.default.fileExists(atPath: exactURL.path))
        #expect(exactURL.deletingLastPathComponent() == OneViewResourceBundle.resourceRootURL)
        #expect(
            try SupportedFormatsCatalog.load(from: exactURL)
                == SupportedFormatsCatalog.shared
        )
    }

    @Test func nestedSwiftPMBundleUsesItsContentsResourcesDirectory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "OneView-Resource-Root-\(UUID().uuidString).bundle",
            isDirectory: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let resources = directory.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(
            at: resources.appendingPathComponent("DocumentRenderer", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data().write(to: resources.appendingPathComponent("SupportedFormats.json"))
        try Data().write(to: resources.appendingPathComponent("ReleasePerformanceBudgets.json"))
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.oneview.resource-root.\(UUID().uuidString)",
            "CFBundlePackageType": "BNDL",
        ]
        try PropertyListSerialization.data(
            fromPropertyList: info,
            format: .xml,
            options: 0
        ).write(to: directory.appendingPathComponent("Contents/Info.plist"))
        let bundle = try #require(Bundle(url: directory))

        #expect(OneViewResourceBundle.resourceRoot(in: bundle) == resources)
    }

    @Test func htmlRemainsOpenableWithoutClaimingTheBrowserRole() throws {
        let html = try #require(SupportedFormatsCatalog.definition(for: "HTML"))

        #expect(html.category == .text)
        #expect(html.textSyntax == "html")
        #expect(!html.defaultAssociation)
        #expect(TextDocumentFormat.detectExplicit(filenameExtension: "html") == .source(.html))
        #expect(!DefaultFileAssociationPolicy.defaultExtensions.contains("html"))
        #expect(
            !DefaultFileAssociationPolicy.defaultContentTypeIdentifiers
                .contains(html.contentType)
        )
        #expect(
            DefaultFileAssociationPolicy.defaultContentTypeIdentifiers
                == SupportedFormatsCatalog.defaultAssociationContentTypeIdentifiers
        )
    }

    @Test func mermaidExportAndTextSyntaxComeFromTheSameManifest() throws {
        let exported = try #require(SupportedFormatsCatalog.shared.exportedTypes.first {
            $0.identifier == "com.oneview.mermaid"
        })

        #expect(Set(exported.extensions) == ["mmd", "mermaid"])
        #expect(exported.descriptionKey == "format.exported.mermaid")
        for extensionName in exported.extensions {
            let format = try #require(SupportedFormatsCatalog.definition(for: extensionName))
            #expect(format.contentType == exported.identifier)
            #expect(format.textSyntax == "mermaid")
            #expect(TextDocumentFormat.detectExplicit(filenameExtension: extensionName) == .mermaid)
        }
    }

    @Test func damagedSchemaAndDuplicateExtensionsAreRejected() throws {
        let valid = SupportedFormatsCatalog.shared
        let first = try #require(valid.formats.first)
        let encoder = JSONEncoder()

        let future = SupportedFormatsManifest(
            schemaVersion: 3,
            categories: valid.categories,
            exportedTypes: valid.exportedTypes,
            formats: valid.formats
        )
        #expect(throws: SupportedFormatsCatalogError.unsupportedSchema(3)) {
            try SupportedFormatsCatalog.decode(encoder.encode(future))
        }

        let missingCategory = SupportedFormatsManifest(
            schemaVersion: SupportedFormatsCatalog.currentSchemaVersion,
            categories: Array(valid.categories.dropLast()),
            exportedTypes: valid.exportedTypes,
            formats: valid.formats
        )
        #expect(throws: SupportedFormatsCatalogError.invalidCategories) {
            try SupportedFormatsCatalog.decode(encoder.encode(missingCategory))
        }

        let duplicate = SupportedFormatsManifest(
            schemaVersion: SupportedFormatsCatalog.currentSchemaVersion,
            categories: valid.categories,
            exportedTypes: valid.exportedTypes,
            formats: valid.formats + [first]
        )
        #expect(throws: SupportedFormatsCatalogError.duplicateExtension(
            first.extension
        )) {
            try SupportedFormatsCatalog.decode(encoder.encode(duplicate))
        }

        let systemDependent = try #require(valid.formats.first {
            $0.runtimeHint == .raster && $0.systemDependent
        })
        let falseRuntimeContract = SupportedFormatDefinition(
            extension: systemDependent.extension,
            category: systemDependent.category,
            runtimeHint: systemDependent.runtimeHint,
            textSyntax: systemDependent.textSyntax,
            launchServicesRole: systemDependent.launchServicesRole,
            contentType: systemDependent.contentType,
            defaultAssociation: systemDependent.defaultAssociation,
            systemDependent: false
        )
        let damagedRuntime = SupportedFormatsManifest(
            schemaVersion: SupportedFormatsCatalog.currentSchemaVersion,
            categories: valid.categories,
            exportedTypes: valid.exportedTypes,
            formats: valid.formats.map {
                $0.extension == falseRuntimeContract.extension ? falseRuntimeContract : $0
            }
        )
        #expect(throws: SupportedFormatsCatalogError.invalidRuntime(
            falseRuntimeContract.extension
        )) {
            try SupportedFormatsCatalog.decode(encoder.encode(damagedRuntime))
        }
    }
}
