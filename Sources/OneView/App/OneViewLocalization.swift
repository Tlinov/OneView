import Foundation

enum OneViewL10n {
    static func string(
        _ key: String,
        _ arguments: CVarArg...,
        locale: Locale = .current
    ) -> String {
        let format = localizedFormat(
            key,
            resourceBundle: OneViewResourceBundle.shared,
            preferredLanguages: Locale.preferredLanguages
        )
        if arguments.isEmpty { return format }
        return String(format: format, locale: locale, arguments: arguments)
    }

    static func localizedFormat(
        _ key: String,
        resourceBundle: Bundle,
        preferredLanguages: [String]
    ) -> String {
        let bundledValue = resourceBundle.localizedString(
            forKey: key,
            value: key,
            table: "Localizable"
        )
        return if bundledValue != key {
            bundledValue
        } else {
            sourceString(key, preferredLanguages: preferredLanguages) ?? key
        }
    }

    static func sourceString(
        _ key: String,
        preferredLanguages: [String]
    ) -> String? {
        let supportedLanguages: Set = ["en", "ru"]
        let language = preferredLanguages.lazy
            .map {
                $0.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" })
                    .first.map(String.init) ?? ""
            }
            .first(where: supportedLanguages.contains) ?? "en"
        return sourceCatalog[key]?[language] ?? sourceCatalog[key]?["en"]
    }

    /// SwiftPM CLI currently copies a processed String Catalog as source data
    /// in its development resource bundle. Packaged apps carry compiled
    /// `.lproj` strings, while this fallback keeps `swift run` and hostless
    /// tests on the same catalog instead of introducing generated duplicates.
    private static let sourceCatalog: [String: [String: String]] = {
        let url = OneViewResourceBundle.shared.bundleURL
            .appendingPathComponent("Localizable.xcstrings")
        guard let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(SourceCatalog.self, from: data)
        else { return [:] }
        return catalog.strings.mapValues { entry in
            entry.localizations.mapValues(\.stringUnit.value)
        }
    }()
}

private struct SourceCatalog: Decodable {
    let strings: [String: SourceCatalogEntry]
}

private struct SourceCatalogEntry: Decodable {
    let localizations: [String: SourceCatalogLocalization]
}

private struct SourceCatalogLocalization: Decodable {
    let stringUnit: SourceCatalogStringUnit
}

private struct SourceCatalogStringUnit: Decodable {
    let value: String
}
