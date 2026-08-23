#!/usr/bin/env swift

import Foundation

private struct Manifest: Decodable {
    let schemaVersion: Int
    let exportedTypes: [ExportedType]
    let formats: [Format]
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
    let description: String
    let conformsTo: [String]
    let mimeType: String
    let extensions: [String]
}

private enum GeneratorError: LocalizedError {
    case usage
    case invalidManifest

    var errorDescription: String? {
        switch self {
        case .usage: "usage: generate-info-plist.swift BASE_PLIST FORMAT_MANIFEST OUTPUT_PLIST"
        case .invalidManifest: "SupportedFormats.json has an unsupported shape"
        }
    }
}

do {
    guard CommandLine.arguments.count == 4 else { throw GeneratorError.usage }
    let baseURL = URL(fileURLWithPath: CommandLine.arguments[1])
    let manifestURL = URL(fileURLWithPath: CommandLine.arguments[2])
    let outputURL = URL(fileURLWithPath: CommandLine.arguments[3])
    let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
    guard manifest.schemaVersion == 1 else { throw GeneratorError.invalidManifest }
    guard var plist = try PropertyListSerialization.propertyList(
        from: Data(contentsOf: baseURL),
        format: nil
    ) as? [String: Any] else { throw GeneratorError.invalidManifest }

    let categoryOrder = ["images", "pdf", "video", "text"]
    let categoryNames = [
        "images": "Images",
        "pdf": "PDF Documents",
        "video": "Video",
        "text": "Text and Code",
    ]
    let unsafeContentTypes = Set(Dictionary(grouping: manifest.formats, by: \.contentType)
        .filter { $0.value.contains(where: { !$0.defaultAssociation }) }
        .map(\.key))

    var documentTypes = try categoryOrder.map { category -> [String: Any] in
        let formats = manifest.formats
            .filter { $0.category == category && $0.defaultAssociation }
            .sorted { $0.extension < $1.extension }
        guard let first = formats.first,
              formats.allSatisfy({ $0.launchServicesRole == first.launchServicesRole })
        else { throw GeneratorError.invalidManifest }
        var entry: [String: Any] = [
            "CFBundleTypeName": categoryNames[category] ?? category,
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
    for category in categoryOrder {
        let explicitFormats = manifest.formats
            .filter { $0.category == category && !$0.defaultAssociation }
            .sorted { $0.extension < $1.extension }
        guard !explicitFormats.isEmpty else { continue }
        guard let first = explicitFormats.first,
              explicitFormats.allSatisfy({ $0.launchServicesRole == first.launchServicesRole })
        else { throw GeneratorError.invalidManifest }
        documentTypes.append([
            "CFBundleTypeName": "Explicit \(categoryNames[category] ?? category)",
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
                "UTTypeDescription": exportedType.description,
                "UTTypeConformsTo": exportedType.conformsTo.sorted(),
                "UTTypeTagSpecification": [
                    "public.filename-extension": exportedType.extensions.sorted(),
                    "public.mime-type": exportedType.mimeType,
                ],
            ] as [String: Any]
        }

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
