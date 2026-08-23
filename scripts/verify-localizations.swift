#!/usr/bin/env swift

import Foundation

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

private enum VerificationError: LocalizedError {
    case usage
    case invalidCatalog(String)

    var errorDescription: String? {
        switch self {
        case .usage:
            "usage: verify-localizations.swift LOCALIZABLE_XCSTRINGS COMPILED_RESOURCES"
        case let .invalidCatalog(reason):
            "Invalid OneView localization catalog: \(reason)"
        }
    }
}

private func compiledStrings(at url: URL) throws -> [String: String] {
    let data = try Data(contentsOf: url)
    guard let strings = try PropertyListSerialization.propertyList(
        from: data,
        format: nil
    ) as? [String: String] else {
        throw VerificationError.invalidCatalog("\(url.path) is not a strings dictionary")
    }
    return strings
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard arguments.count >= 2 else { throw VerificationError.usage }
    let sourceURL = URL(fileURLWithPath: arguments[0])
    let resourcesURL = URL(fileURLWithPath: arguments[1])
    let catalog = try JSONDecoder().decode(
        StringCatalog.self,
        from: Data(contentsOf: sourceURL)
    )
    guard catalog.sourceLanguage == "en", catalog.version == "1.0" else {
        throw VerificationError.invalidCatalog("unsupported language or schema version")
    }

    for language in ["en", "ru"] {
        var expected: [String: String] = [:]
        for (key, entry) in catalog.strings {
            guard let unit = entry.localizations[language]?.stringUnit,
                  unit.state == "translated",
                  !unit.value.isEmpty
            else {
                throw VerificationError.invalidCatalog(
                    "\(key) has no complete \(language) translation"
                )
            }
            expected[key] = unit.value
        }
        let compiledURL = resourcesURL
            .appendingPathComponent("\(language).lproj", isDirectory: true)
            .appendingPathComponent("Localizable.strings")
        let compiled = try compiledStrings(at: compiledURL)
        guard compiled == expected else {
            let missing = Set(expected.keys).subtracting(compiled.keys).sorted()
            let extra = Set(compiled.keys).subtracting(expected.keys).sorted()
            let changed = Set(expected.keys).intersection(compiled.keys).filter {
                expected[$0] != compiled[$0]
            }.sorted()
            throw VerificationError.invalidCatalog(
                "\(language) compiled output drifted; missing=\(missing), extra=\(extra), changed=\(changed)"
            )
        }
    }
    if arguments.contains("-AppleLanguages") {
        let activeLanguage = UserDefaults.standard.stringArray(forKey: "AppleLanguages")?
            .first?
            .lowercased()
            .split(separator: "-")
            .first
            .map(String.init) ?? catalog.sourceLanguage
        guard ["en", "ru"].contains(activeLanguage) else {
            throw VerificationError.invalidCatalog(
                "unsupported AppleLanguages contract: \(activeLanguage)"
            )
        }
        print("Verified compiled localizations with AppleLanguages=\(activeLanguage)")
    } else {
        print("Verified compiled English and Russian localizations")
    }
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(EXIT_FAILURE)
}
