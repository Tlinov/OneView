import AppKit
import Foundation

/// The installed-app gate asks the real process for this receipt. The receipt
/// is written only after the localized menu, Settings, and Help accessibility
/// trees exist in the packaged resource environment.
@MainActor
enum OneViewRuntimeVerification {
    private static let outputEnvironmentKey = "ONEVIEW_RUNTIME_VERIFICATION_OUTPUT"
    private static let localizedKeys = [
        "menu.file",
        "menu.edit",
        "menu.view",
        "menu.window",
        "menu.help",
        "menu.help.oneview_help",
        "help.window.title",
        "help.tagline",
        "help.section.open.title",
        "help.section.open.body",
        "help.section.zoom.title",
        "help.section.zoom.body",
        "help.section.documents.title",
        "help.section.documents.body",
        "help.section.edit.title",
        "help.section.edit.body",
        "settings.window.title",
        "settings.tab.viewing",
        "settings.tab.files",
        "viewer.loading",
        "error.preview",
        "error.pdf_password",
        "file.rename.title",
        "viewer.open.title",
        "text.save",
        "format.category.images",
    ]

    static var isRequested: Bool {
        ProcessInfo.processInfo.environment[outputEnvironmentKey]?.isEmpty == false
    }

    static func writeIfRequested(
        viewerWindow: NSWindow,
        settingsController: OneViewSettingsWindowController,
        helpController: OneViewHelpWindowController
    ) {
        guard let outputPath = ProcessInfo.processInfo.environment[outputEnvironmentKey],
              !outputPath.isEmpty
        else { return }

        Task { @MainActor in
            do {
                settingsController.present()
                helpController.present()
                guard let settingsWindow = settingsController.window,
                      let helpWindow = helpController.window,
                      let mainMenu = NSApp.mainMenu
                else { throw OneViewRuntimeVerificationError.missingInterface }
                let localizedStrings = Dictionary(uniqueKeysWithValues: localizedKeys.map {
                    ($0, OneViewL10n.string($0))
                })
                let evidence = try await waitForInterfaceEvidence(
                    mainMenu: mainMenu,
                    settingsWindow: settingsWindow,
                    helpWindow: helpWindow,
                    localizedStrings: localizedStrings
                )
                viewerWindow.contentView?.layoutSubtreeIfNeeded()

                let receipt = Receipt(
                    schemaVersion: 2,
                    language: activeLanguage(),
                    localizedStrings: localizedStrings,
                    menuTitles: evidence.menuTitles,
                    settingsAccessibilityStrings: evidence.settingsAccessibility,
                    helpAccessibilityStrings: evidence.helpAccessibility,
                    userFacingExamples: [
                        "loading": OneViewL10n.string("viewer.loading", "fixture.svg"),
                        "previewError": OneViewPreviewError.renderingFailed.localizedDescription,
                        "pdfPasswordError": PresentationPreparationError.passwordProtected
                            .localizedDescription,
                    ],
                    viewerContentSize: .init(viewerWindow.contentView?.bounds.size ?? .zero),
                    settingsContentSize: .init(settingsWindow.contentView?.bounds.size ?? .zero),
                    helpContentSize: .init(helpWindow.contentView?.bounds.size ?? .zero)
                )
                let output = URL(fileURLWithPath: outputPath)
                try FileManager.default.createDirectory(
                    at: output.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                var data = try encoder.encode(receipt)
                data.append(0x0A)
                try data.write(to: output, options: .atomic)
                settingsWindow.orderOut(nil)
                helpWindow.orderOut(nil)
            } catch {
                let failure = URL(fileURLWithPath: outputPath + ".error")
                try? Data(String(describing: error).utf8).write(to: failure, options: .atomic)
            }
        }
    }

    private static func waitForInterfaceEvidence(
        mainMenu: NSMenu,
        settingsWindow: NSWindow,
        helpWindow: NSWindow,
        localizedStrings: [String: String]
    ) async throws -> InterfaceEvidence {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(4))
        repeat {
            settingsWindow.contentView?.layoutSubtreeIfNeeded()
            helpWindow.contentView?.layoutSubtreeIfNeeded()
            let menuTitles = menuTitles(in: mainMenu)
            let settingsAccessibility = accessibilityStrings(in: settingsWindow)
            let helpAccessibility = accessibilityStrings(in: helpWindow)
            if (try? requireInterfaceEvidence(
                localizedStrings: localizedStrings,
                menuTitles: menuTitles,
                settingsAccessibility: settingsAccessibility,
                helpAccessibility: helpAccessibility
            )) != nil {
                return InterfaceEvidence(
                    menuTitles: menuTitles,
                    settingsAccessibility: settingsAccessibility,
                    helpAccessibility: helpAccessibility
                )
            }
            try await Task.sleep(for: .milliseconds(50))
        } while clock.now < deadline
        throw OneViewRuntimeVerificationError.missingAccessibility
    }

    private static func requireInterfaceEvidence(
        localizedStrings: [String: String],
        menuTitles: [String],
        settingsAccessibility: [String],
        helpAccessibility: [String]
    ) throws {
        for key in [
            "menu.file", "menu.edit", "menu.view", "menu.window", "menu.help",
            "menu.help.oneview_help",
        ] {
            guard localizedStrings[key].map(menuTitles.contains) == true else {
                throw OneViewRuntimeVerificationError.missingInterface
            }
        }
        for key in ["settings.window.title", "settings.tab.viewing", "settings.tab.files"] {
            guard localizedStrings[key].map(settingsAccessibility.contains) == true else {
                throw OneViewRuntimeVerificationError.missingAccessibility
            }
        }
        for key in [
            "help.window.title",
            "help.tagline",
            "help.section.open.title",
            "help.section.open.body",
            "help.section.zoom.title",
            "help.section.zoom.body",
            "help.section.documents.title",
            "help.section.documents.body",
            "help.section.edit.title",
            "help.section.edit.body",
        ] {
            guard localizedStrings[key].map(helpAccessibility.contains) == true else {
                throw OneViewRuntimeVerificationError.missingAccessibility
            }
        }
    }

    private static func menuTitles(in menu: NSMenu) -> [String] {
        var titles: [String] = []
        for item in menu.items {
            if !item.title.isEmpty { titles.append(item.title) }
            if let submenu = item.submenu {
                titles.append(contentsOf: menuTitles(in: submenu))
            }
        }
        return Array(Set(titles)).sorted()
    }

    private static func accessibilityStrings(
        in root: any NSAccessibilityProtocol
    ) -> [String] {
        var values: Set<String> = []
        var visited: Set<ObjectIdentifier> = []
        collectAccessibilityStrings(from: root, values: &values, visited: &visited)
        return values.sorted()
    }

    private static func collectAccessibilityStrings(
        from root: any NSAccessibilityProtocol,
        values: inout Set<String>,
        visited: inout Set<ObjectIdentifier>
    ) {
        let object = root as AnyObject
        guard visited.insert(ObjectIdentifier(object)).inserted else { return }
        for value in [
            root.accessibilityTitle(),
            root.accessibilityLabel(),
            root.accessibilityValue() as? String,
        ].compactMap(\.self) where !value.isEmpty {
            values.insert(value)
        }

        var children = root.accessibilityChildren() ?? []
        if let window = root as? NSWindow, let contentView = window.contentView {
            children.append(contentView)
        }
        if let view = root as? NSView {
            children.append(contentsOf: view.subviews)
        }
        for child in children {
            guard let child = child as? any NSAccessibilityProtocol else { continue }
            collectAccessibilityStrings(from: child, values: &values, visited: &visited)
        }
    }

    private static func activeLanguage() -> String {
        Locale.preferredLanguages.first?
            .lowercased()
            .split(whereSeparator: { $0 == "-" || $0 == "_" })
            .first.map(String.init) ?? "en"
    }
}

private extension OneViewRuntimeVerification {
    struct InterfaceEvidence {
        let menuTitles: [String]
        let settingsAccessibility: [String]
        let helpAccessibility: [String]
    }

    struct Receipt: Encodable {
        let schemaVersion: Int
        let language: String
        let localizedStrings: [String: String]
        let menuTitles: [String]
        let settingsAccessibilityStrings: [String]
        let helpAccessibilityStrings: [String]
        let userFacingExamples: [String: String]
        let viewerContentSize: Size
        let settingsContentSize: Size
        let helpContentSize: Size
    }

    struct Size: Encodable {
        let width: Double
        let height: Double

        init(_ size: CGSize) {
            width = size.width
            height = size.height
        }
    }
}

private enum OneViewRuntimeVerificationError: Error {
    case missingInterface
    case missingAccessibility
}
