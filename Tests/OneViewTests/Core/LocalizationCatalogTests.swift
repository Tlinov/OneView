import Foundation
@testable import OneView
import Testing

struct LocalizationCatalogTests {
    @Test func everyStringHasCompleteEnglishAndRussianRepresentations() throws {
        let catalog = try loadCatalog()

        #expect(catalog.sourceLanguage == "en")
        #expect(catalog.version == "1.0")
        #expect(catalog.strings.count >= 170)
        for entry in catalog.strings.values {
            let english = try #require(entry.localizations["en"]?.stringUnit)
            let russian = try #require(entry.localizations["ru"]?.stringUnit)
            #expect(english.state == "translated")
            #expect(russian.state == "translated")
            #expect(!english.value.isEmpty)
            #expect(!russian.value.isEmpty)
            #expect(
                try placeholders(in: english.value)
                    == placeholders(in: russian.value)
            )
        }
    }

    @Test func flagshipSurfacesAreOwnedByTheCatalog() throws {
        let keys = try Set(loadCatalog().strings.keys)
        let required = [
            "menu.application.check_updates",
            "menu.help",
            "menu.help.oneview_help",
            "help.window.title",
            "help.section.open.title",
            "help.section.zoom.title",
            "help.section.documents.title",
            "help.section.edit.title",
            "settings.playback.svg_scripts",
            "settings.default.partial_accessibility",
            "viewer.loading",
            "viewer.placeholder.title",
            "error.source_too_large",
            "error.memory_reservation",
            "error.editor_start",
            "format.category.text",
            "format.exported.mermaid",
        ]
        #expect(required.allSatisfy(keys.contains))
    }

    @Test func rawSwiftPMFallbackResolvesEnglishRussianAndEnglishFallback() {
        #expect(
            OneViewL10n.sourceString("menu.file", preferredLanguages: ["en-US"])
                == "File"
        )
        #expect(
            OneViewL10n.sourceString("menu.file", preferredLanguages: ["ru-RU"])
                == "Файл"
        )
        #expect(
            OneViewL10n.sourceString("menu.file", preferredLanguages: ["fr-FR"])
                == "File"
        )
        #expect(
            OneViewL10n.sourceString("menu.file", preferredLanguages: ["en-US", "ru"])
                == "File"
        )
        #expect(
            OneViewL10n.sourceString("menu.file", preferredLanguages: ["fr-FR", "ru-RU"])
                == "Файл"
        )
        #expect(
            OneViewL10n.sourceString("missing.localization.key", preferredLanguages: ["ru"])
                == nil
        )
    }

    @Test func menuSettingsAndHelpUseKeysCompleteInBothLanguages() throws {
        let catalog = try loadCatalog()
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let sourceURLs = [
            "Sources/OneViewApplication/App/OneViewMenuController.swift",
            "Sources/OneViewApplication/App/OneViewSettingsWindowController.swift",
            "Sources/OneViewApplication/App/OneViewHelpWindowController.swift",
            "Sources/OneViewApplication/UI/OneViewSettingsView.swift",
            "Sources/OneViewApplication/UI/OneViewHelpView.swift",
        ].map { root.appendingPathComponent($0) }
        let expression = try NSRegularExpression(
            pattern: #"OneViewL10n\.string\(\s*\"([^\"]+)\""#
        )
        var keys: Set = [
            "settings.default.assign",
            "settings.default.assign_all",
        ]
        for url in sourceURLs {
            let source = try String(contentsOf: url, encoding: .utf8)
            let range = NSRange(source.startIndex..., in: source)
            for match in expression.matches(in: source, range: range) {
                guard let keyRange = Range(match.range(at: 1), in: source) else { continue }
                keys.insert(String(source[keyRange]))
            }
        }

        #expect(keys.count >= 60)
        for key in keys {
            let entry = try #require(catalog.strings[key])
            #expect(entry.localizations["en"]?.stringUnit.state == "translated")
            #expect(entry.localizations["ru"]?.stringUnit.state == "translated")
        }
    }

    @Test func swiftPackageRuntimeResolvesTheRawCatalogInsteadOfShowingKeys() {
        let viewing = OneViewL10n.string("settings.tab.viewing")
        #expect(["Viewing", "Просмотр"].contains(viewing))
        #expect(OneViewL10n.string("format.category.pdf") == "PDF")
        #expect(!OneViewL10n.string(
            "error.source_too_large",
            Int64(20),
            Int64(10)
        ).contains("error.source_too_large"))
    }

    @Test func embeddingHostCannotOverrideOneViewLocalizationKeys() throws {
        let host = try makeLocalizationBundle(
            identifier: "test.host.\(UUID().uuidString)",
            key: "shared.key",
            value: "Host value"
        )
        let oneView = try makeLocalizationBundle(
            identifier: "test.oneview.\(UUID().uuidString)",
            key: "shared.key",
            value: "OneView value"
        )
        defer {
            try? FileManager.default.removeItem(at: host.bundleURL)
            try? FileManager.default.removeItem(at: oneView.bundleURL)
        }

        #expect(host.localizedString(forKey: "shared.key", value: nil, table: nil) == "Host value")
        #expect(
            OneViewL10n.localizedFormat(
                "shared.key",
                resourceBundle: oneView,
                preferredLanguages: ["en"]
            ) == "OneView value"
        )
    }

    private func loadCatalog() throws -> LocalizationCatalog {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let url = root.appendingPathComponent(
            "Sources/OneView/Resources/Localizable.xcstrings"
        )
        return try JSONDecoder().decode(
            LocalizationCatalog.self,
            from: Data(contentsOf: url)
        )
    }

    private func placeholders(in value: String) throws -> [String] {
        let expression = try NSRegularExpression(
            pattern: #"%(?:\d+\$)?(?:@|lld|ld|d|f)"#
        )
        let range = NSRange(value.startIndex..., in: value)
        return expression.matches(in: value, range: range).compactMap {
            Range($0.range, in: value).map { String(value[$0]) }
        }
    }

    private func makeLocalizationBundle(
        identifier: String,
        key: String,
        value: String
    ) throws -> Bundle {
        let bundleURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).bundle", isDirectory: true)
        let localizationURL = bundleURL
            .appendingPathComponent("Contents/Resources/en.lproj", isDirectory: true)
        try FileManager.default.createDirectory(
            at: localizationURL,
            withIntermediateDirectories: true
        )
        let plist: [String: Any] = [
            "CFBundleIdentifier": identifier,
            "CFBundleDevelopmentRegion": "en",
            "CFBundleName": "LocalizationFixture",
            "CFBundlePackageType": "BNDL",
        ]
        let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        ).write(to: plistURL)
        try "\"\(key)\" = \"\(value)\";\n".write(
            to: localizationURL.appendingPathComponent("Localizable.strings"),
            atomically: true,
            encoding: .utf8
        )
        return try #require(Bundle(url: bundleURL))
    }
}

private struct LocalizationCatalog: Decodable {
    let sourceLanguage: String
    let strings: [String: LocalizationEntry]
    let version: String
}

private struct LocalizationEntry: Decodable {
    let localizations: [String: Localization]
}

private struct Localization: Decodable {
    let stringUnit: LocalizationStringUnit
}

private struct LocalizationStringUnit: Decodable {
    let state: String
    let value: String
}
