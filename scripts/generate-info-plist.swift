#!/usr/bin/env swift

import Foundation

private struct Manifest: Decodable {
    let schemaVersion: Int
    let categories: [Category]
    let exportedTypes: [ExportedType]
    let formats: [Format]
}

private struct Category: Decodable {
    let category: String
    let displayNameKey: String
}

private struct Format: Decodable {
    let `extension`: String
    let category: String
    let launchServicesRole: String
    let contentType: String
    let defaultAssociation: Bool
}

private struct ExportedType: Decodable {
    let identifier: String
    let descriptionKey: String
    let conformsTo: [String]
    let mimeType: String
    let extensions: [String]
}

private struct StringCatalog: Decodable {
    let sourceLanguage: String
    let strings: [String: Entry]
    let version: String

    struct Entry: Decodable {
        let localizations: [String: Localization]
    }

    struct Localization: Decodable {
        let stringUnit: StringUnit
    }

    struct StringUnit: Decodable {
        let state: String
        let value: String
    }
}

private enum GeneratorError: LocalizedError {
    case usage
    case invalidManifest

    var errorDescription: String? {
        switch self {
        case .usage:
            "usage: generate-info-plist.swift BASE_PLIST FORMAT_MANIFEST "
                + "LOCALIZABLE_XCSTRINGS OUTPUT_PLIST OUTPUT_RESOURCES"
        case .invalidManifest: "SupportedFormats.json has an unsupported shape"
        }
    }
}

private let supportedLanguages = ["en", "ru"]

private func escapedStringsValue(_ value: String) -> String {
    value
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
        .replacingOccurrences(of: "\n", with: "\\n")
        .replacingOccurrences(of: "\r", with: "\\r")
        .replacingOccurrences(of: "\t", with: "\\t")
}

private func writeInfoPlistLocalizations(
    catalog: StringCatalog,
    keys: Set<String>,
    resourcesURL: URL
) throws {
    guard catalog.sourceLanguage == "en", catalog.version == "1.0" else {
        throw GeneratorError.invalidManifest
    }
    for language in supportedLanguages {
        let rows = try keys.sorted().map { key -> String in
            guard let unit = catalog.strings[key]?.localizations[language]?.stringUnit,
                  unit.state == "translated",
                  !unit.value.isEmpty
            else { throw GeneratorError.invalidManifest }
            return "\"\(escapedStringsValue(key))\" = \""
                + "\(escapedStringsValue(unit.value))\";"
        }
        let localizationURL = resourcesURL
            .appendingPathComponent("\(language).lproj", isDirectory: true)
        try FileManager.default.createDirectory(
            at: localizationURL,
            withIntermediateDirectories: true
        )
        let output = rows.joined(separator: "\n") + "\n"
        try Data(output.utf8).write(
            to: localizationURL.appendingPathComponent("InfoPlist.strings"),
            options: .atomic
        )
    }
}

do {
    guard CommandLine.arguments.count == 6 else { throw GeneratorError.usage }
    let baseURL = URL(fileURLWithPath: CommandLine.arguments[1])
    let manifestURL = URL(fileURLWithPath: CommandLine.arguments[2])
    let localizationURL = URL(fileURLWithPath: CommandLine.arguments[3])
    let outputURL = URL(fileURLWithPath: CommandLine.arguments[4])
    let resourcesURL = URL(fileURLWithPath: CommandLine.arguments[5], isDirectory: true)
    let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
    let localizations = try JSONDecoder().decode(
        StringCatalog.self,
        from: Data(contentsOf: localizationURL)
    )
    guard manifest.schemaVersion == 2 else { throw GeneratorError.invalidManifest }
    guard var plist = try PropertyListSerialization.propertyList(
        from: Data(contentsOf: baseURL),
        format: nil
    ) as? [String: Any] else { throw GeneratorError.invalidManifest }

    guard Set(manifest.categories.map(\.category)).count == manifest.categories.count,
          Set(manifest.categories.map(\.category)) == Set(manifest.formats.map(\.category)),
          manifest.categories.allSatisfy({ category in
              category.displayNameKey == "format.category.\(category.category)"
          })
    else { throw GeneratorError.invalidManifest }
    let unsafeContentTypes = Set(Dictionary(grouping: manifest.formats, by: \.contentType)
        .filter { $0.value.contains(where: { !$0.defaultAssociation }) }
        .map(\.key))

    var documentTypes = try manifest.categories.map { category -> [String: Any] in
        let formats = manifest.formats
            .filter { $0.category == category.category && $0.defaultAssociation }
            .sorted { $0.extension < $1.extension }
        guard let first = formats.first,
              formats.allSatisfy({ $0.launchServicesRole == first.launchServicesRole })
        else { throw GeneratorError.invalidManifest }
        var entry: [String: Any] = [
            "CFBundleTypeName": category.displayNameKey,
            "CFBundleTypeRole": first.launchServicesRole,
            "LSHandlerRank": "Default",
            "CFBundleTypeExtensions": formats.map(\.extension),
        ]
        let contentTypes = Set(formats.map(\.contentType))
            .subtracting(unsafeContentTypes)
            .sorted()
        if !contentTypes.isEmpty {
            entry["LSItemContentTypes"] = contentTypes
        }
        return entry
    }
    for category in manifest.categories {
        let explicitFormats = manifest.formats
            .filter { $0.category == category.category && !$0.defaultAssociation }
            .sorted { $0.extension < $1.extension }
        guard !explicitFormats.isEmpty else { continue }
        guard let first = explicitFormats.first,
              explicitFormats.allSatisfy({ $0.launchServicesRole == first.launchServicesRole })
        else { throw GeneratorError.invalidManifest }
        documentTypes.append([
            "CFBundleTypeName": category.displayNameKey,
            "CFBundleTypeRole": first.launchServicesRole,
            "LSHandlerRank": "Alternate",
            "CFBundleTypeExtensions": explicitFormats.map(\.extension),
        ])
    }
    plist["CFBundleDocumentTypes"] = documentTypes
    plist["UTExportedTypeDeclarations"] = manifest.exportedTypes
        .sorted { $0.identifier < $1.identifier }
        .map { exportedType in
            [
                "UTTypeIdentifier": exportedType.identifier,
                "UTTypeDescription": exportedType.descriptionKey,
                "UTTypeConformsTo": exportedType.conformsTo.sorted(),
                "UTTypeTagSpecification": [
                    "public.filename-extension": exportedType.extensions.sorted(),
                    "public.mime-type": exportedType.mimeType,
                ],
            ] as [String: Any]
        }
    plist["CFBundleLocalizations"] = supportedLanguages

    let localizationKeys = Set(
        manifest.categories.map(\.displayNameKey)
            + manifest.exportedTypes.map(\.descriptionKey)
    )
    try writeInfoPlistLocalizations(
        catalog: localizations,
        keys: localizationKeys,
        resourcesURL: resourcesURL
    )

    let data = try PropertyListSerialization.data(
        fromPropertyList: plist,
        format: .xml,
        options: 0
    )
    try data.write(to: outputURL, options: .atomic)
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(EXIT_FAILURE)
}
