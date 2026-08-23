import Foundation

package enum SupportedRuntimeHint: String, Codable {
    case raster
    case pdf
    case svg
    case video
    case text
}

package struct SupportedFormatDefinition: Codable, Equatable {
    package let `extension`: String
    package let category: FileCategory
    package let runtimeHint: SupportedRuntimeHint
    package let textSyntax: String?
    package let launchServicesRole: String
    package let contentType: String
    package let defaultAssociation: Bool
    package let systemDependent: Bool
}

package struct SupportedFormatCategoryDefinition: Codable, Equatable {
    package let category: FileCategory
    package let displayNameKey: String
}

package struct SupportedExportedTypeDefinition: Codable, Equatable {
    package let identifier: String
    package let descriptionKey: String
    package let conformsTo: [String]
    package let mimeType: String
    package let extensions: [String]
}

package struct SupportedFormatsManifest: Codable, Equatable {
    package let schemaVersion: Int
    package let categories: [SupportedFormatCategoryDefinition]
    package let exportedTypes: [SupportedExportedTypeDefinition]
    package let formats: [SupportedFormatDefinition]
}

package enum SupportedFormatsCatalog {
    package static let currentSchemaVersion = 2

    package static let shared: SupportedFormatsManifest = {
        do {
            return try load(from: resourceURL())
        } catch {
            preconditionFailure("OneView format catalog is unavailable: \(error.localizedDescription)")
        }
    }()

    package static func load(from url: URL) throws -> SupportedFormatsManifest {
        try decode(Data(contentsOf: url, options: .mappedIfSafe))
    }

    package static func decode(_ data: Data) throws -> SupportedFormatsManifest {
        let manifest = try JSONDecoder().decode(SupportedFormatsManifest.self, from: data)
        try validate(manifest)
        return manifest
    }

    package static func definition(for extensionName: String) -> SupportedFormatDefinition? {
        definitionsByExtension[extensionName.lowercased()]
    }

    package static func displayNameKey(for category: FileCategory) -> String {
        guard let definition = categoriesByIdentifier[category] else {
            preconditionFailure("Missing format category: \(category.rawValue)")
        }
        return definition.displayNameKey
    }

    package static var bundledResourceURL: URL {
        OneViewResourceBundle.resourceRootURL.appendingPathComponent("SupportedFormats.json")
    }

    package static var allExtensions: Set<String> {
        Set(shared.formats.map(\.extension))
    }

    package static var allContentTypeIdentifiers: Set<String> {
        Set(shared.formats.map(\.contentType))
    }

    package static var defaultAssociationExtensions: Set<String> {
        Set(shared.formats.lazy
            .filter(\.defaultAssociation)
            .map(\.extension))
    }

    /// A content type is safe to claim only when every manifest entry sharing
    /// it is a default association. This keeps broad `public.text` out because
    /// HTML is explicitly alternate, without teaching another owner about HTML.
    package static var defaultAssociationContentTypeIdentifiers: Set<String> {
        let alternateContentTypes = Set(shared.formats.lazy
            .filter { !$0.defaultAssociation }
            .map(\.contentType))
        return allContentTypeIdentifiers.subtracting(alternateContentTypes)
    }

    package static func extensions(
        in categories: Set<FileCategory>
    ) -> Set<String> {
        Set(shared.formats.lazy
            .filter { categories.contains($0.category) }
            .map(\.extension))
    }

    package static func contentTypeIdentifiers(
        in categories: Set<FileCategory>
    ) -> Set<String> {
        Set(shared.formats.lazy
            .filter { categories.contains($0.category) }
            .map(\.contentType))
    }

    private static let definitionsByExtension = Dictionary(
        uniqueKeysWithValues: shared.formats.map { ($0.extension, $0) }
    )

    private static let categoriesByIdentifier = Dictionary(
        uniqueKeysWithValues: shared.categories.map { ($0.category, $0) }
    )

    private static func resourceURL() throws -> URL {
        let package = bundledResourceURL
        if FileManager.default.fileExists(atPath: package.path) {
            return package
        }
        throw CocoaError(.fileNoSuchFile)
    }

    private static func validate(_ manifest: SupportedFormatsManifest) throws {
        guard manifest.schemaVersion == currentSchemaVersion else {
            throw SupportedFormatsCatalogError.unsupportedSchema(manifest.schemaVersion)
        }
        guard !manifest.formats.isEmpty else {
            throw SupportedFormatsCatalogError.emptyCatalog
        }
        try validateCategories(manifest.categories)
        let definitions = try validateFormats(manifest.formats)
        try validateExportedTypes(manifest.exportedTypes, definitions: definitions)
        guard definitions["html"]?.defaultAssociation == false else {
            throw SupportedFormatsCatalogError.invalidHTMLAssociation
        }
    }

    private static func validateCategories(
        _ categories: [SupportedFormatCategoryDefinition]
    ) throws {
        let categorySet = Set(categories.map(\.category))
        guard categories.count == categorySet.count,
              categorySet == Set(FileCategory.allCases),
              categories.allSatisfy({ definition in
                  definition.displayNameKey == "format.category.\(definition.category.rawValue)"
              })
        else {
            throw SupportedFormatsCatalogError.invalidCategories
        }
    }

    private static func validateFormats(
        _ formats: [SupportedFormatDefinition]
    ) throws -> [String: SupportedFormatDefinition] {
        let validTextSyntaxes = Set(TextDocumentSyntax.allCases.map(\.rawValue))
            .union(["markdown", "mermaid"])
        var definitions: [String: SupportedFormatDefinition] = [:]
        for format in formats {
            try validateFormat(format, validTextSyntaxes: validTextSyntaxes)
            guard definitions.updateValue(format, forKey: format.extension) == nil else {
                throw SupportedFormatsCatalogError.duplicateExtension(format.extension)
            }
        }
        return definitions
    }

    private static func validateFormat(
        _ format: SupportedFormatDefinition,
        validTextSyntaxes: Set<String>
    ) throws {
        let extensionName = format.extension
        guard !extensionName.isEmpty,
              extensionName == extensionName.lowercased(),
              extensionName.unicodeScalars.allSatisfy({
                  CharacterSet.alphanumerics.contains($0)
              })
        else {
            throw SupportedFormatsCatalogError.invalidExtension(extensionName)
        }
        guard (format.category == .text) == (format.runtimeHint == .text),
              (format.category == .text) == (format.textSyntax != nil)
        else {
            throw SupportedFormatsCatalogError.invalidTextContract(extensionName)
        }
        if let textSyntax = format.textSyntax, !validTextSyntaxes.contains(textSyntax) {
            throw SupportedFormatsCatalogError.invalidTextSyntax(textSyntax)
        }
        let dependsOnSystemDecoder = format.runtimeHint == .raster
            || format.runtimeHint == .video
        guard runtimeMatchesCategory(format),
              format.systemDependent == dependsOnSystemDecoder,
              !format.contentType.isEmpty
        else {
            throw SupportedFormatsCatalogError.invalidRuntime(extensionName)
        }
        let expectedRole = format.category == .text ? "Editor" : "Viewer"
        guard format.launchServicesRole == expectedRole else {
            throw SupportedFormatsCatalogError.invalidRole(extensionName)
        }
    }

    private static func runtimeMatchesCategory(_ format: SupportedFormatDefinition) -> Bool {
        switch (format.category, format.runtimeHint) {
        case (.images, .raster), (.images, .svg), (.pdf, .pdf),
             (.video, .video), (.text, .text):
            true
        default:
            false
        }
    }

    private static func validateExportedTypes(
        _ exportedTypes: [SupportedExportedTypeDefinition],
        definitions: [String: SupportedFormatDefinition]
    ) throws {
        var exportedIdentifiers: Set<String> = []
        for exportedType in exportedTypes {
            guard !exportedType.identifier.isEmpty,
                  exportedType.descriptionKey.hasPrefix("format.exported."),
                  !exportedType.extensions.isEmpty,
                  exportedIdentifiers.insert(exportedType.identifier).inserted,
                  Set(exportedType.extensions).count == exportedType.extensions.count,
                  exportedType.extensions.allSatisfy({ extensionName in
                      definitions[extensionName]?.contentType == exportedType.identifier
                  })
            else {
                throw SupportedFormatsCatalogError.invalidExportedType(exportedType.identifier)
            }
        }
    }
}

package enum SupportedFormatsCatalogError: LocalizedError, Equatable {
    case unsupportedSchema(Int)
    case emptyCatalog
    case invalidCategories
    case invalidExtension(String)
    case duplicateExtension(String)
    case invalidTextContract(String)
    case invalidTextSyntax(String)
    case invalidRuntime(String)
    case invalidRole(String)
    case invalidExportedType(String)
    case invalidHTMLAssociation

    package var errorDescription: String? {
        switch self {
        case let .unsupportedSchema(version):
            "Unsupported format catalog schema \(version)."
        case .emptyCatalog:
            "The format catalog is empty."
        case .invalidCategories:
            "The format catalog has invalid categories."
        case let .invalidExtension(extensionName):
            "Invalid format extension: \(extensionName)."
        case let .duplicateExtension(extensionName):
            "Duplicate format extension: \(extensionName)."
        case let .invalidTextContract(extensionName):
            "Invalid text format contract: \(extensionName)."
        case let .invalidTextSyntax(syntax):
            "Invalid text syntax: \(syntax)."
        case let .invalidRuntime(extensionName):
            "Invalid runtime hint: \(extensionName)."
        case let .invalidRole(extensionName):
            "Invalid Launch Services role: \(extensionName)."
        case let .invalidExportedType(identifier):
            "Invalid exported content type: \(identifier)."
        case .invalidHTMLAssociation:
            "HTML must remain an alternate application association."
        }
    }
}
