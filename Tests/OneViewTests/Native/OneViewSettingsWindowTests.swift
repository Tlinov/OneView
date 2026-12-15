import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing
import UniformTypeIdentifiers

@Suite(.serialized, .requiresDesktop)
@MainActor
struct OneViewSettingsWindowTests {
    @Test func oneReusableWindowExposesBothAccessibleTabs() async throws {
        let applicationURL = try makeApplicationBundle()
        defer { try? FileManager.default.removeItem(at: applicationURL) }
        let workspace = SettingsWindowWorkspace(
            applicationURL: applicationURL,
            contentTypes: ["com.adobe.pdf"],
            extensions: ["pdf", "png"]
        )
        let associations = DefaultApplicationAssociationService(
            applicationURL: applicationURL,
            workspace: workspace
        )
        await associations.refreshAll()
        let preferences = OneViewPreferences()
        let controller = OneViewSettingsWindowController(
            preferences: preferences,
            associations: associations,
            associationsDidChange: {}
        )
        let window = try #require(controller.window)
        let originalWindow = window

        defer { window.orderOut(nil) }
        try await requireTab(
            .viewing,
            identifier: "settings.tab.viewing.content",
            labelKey: "settings.tab.viewing",
            controller: controller,
            window: window
        )

        #expect(controller.window === originalWindow)
        #expect(!window.isReleasedWhenClosed)
        #expect(window.styleMask.contains(.titled))
        #expect(window.styleMask.contains(.closable))
        #expect(window.contentView?.bounds.size == OneViewSettingsView.contentSize)
        try await requireTab(
            .files,
            identifier: "settings.tab.files.content",
            labelKey: "settings.tab.files",
            controller: controller,
            window: window
        )

        let settingsWindow = try #require(findElement(
            in: window,
            role: .window,
            title: OneViewL10n.string("settings.window.title")
        ))
        #expect(findElement(
            in: settingsWindow,
            role: .radioButton,
            label: OneViewL10n.string("settings.tab.viewing")
        ) != nil)
        #expect(findElement(
            in: settingsWindow,
            role: .radioButton,
            label: OneViewL10n.string("settings.tab.files")
        ) != nil)
    }

    private func requireTab(
        _ tab: OneViewSettingsTab,
        identifier: String,
        labelKey: String,
        controller: OneViewSettingsWindowController,
        window: NSWindow
    ) async throws {
        controller.present(tab: tab)
        try await Task.sleep(for: .milliseconds(100))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(controller.selectedTab == tab)
        #expect(findElement(in: window, identifier: identifier) != nil)
        let evidence = try #require(OneViewRuntimeVerification.accessibilityElement(
            identifier: identifier,
            in: window
        ))
        #expect(evidence.label == OneViewL10n.string(labelKey))
    }

    private func findElement(
        in root: any NSAccessibilityProtocol,
        identifier: String
    ) -> (any NSAccessibilityProtocol)? {
        if root.accessibilityIdentifier() == identifier { return root }
        for child in accessibilityChildren(of: root) {
            if let match = findElement(in: child, identifier: identifier) { return match }
        }
        return nil
    }

    private func findElement(
        in root: any NSAccessibilityProtocol,
        role: NSAccessibility.Role,
        title: String? = nil,
        label: String? = nil,
        value: String? = nil
    ) -> (any NSAccessibilityProtocol)? {
        let roleMatches = root.accessibilityRole() == role
        let titleMatches = title.map { root.accessibilityTitle() == $0 } ?? true
        let labelMatches = label.map { root.accessibilityLabel() == $0 } ?? true
        let valueMatches = value.map { root.accessibilityValue() as? String == $0 } ?? true
        if roleMatches, titleMatches, labelMatches, valueMatches {
            return root
        }
        for child in accessibilityChildren(of: root) {
            if let match = findElement(
                in: child,
                role: role,
                title: title,
                label: label,
                value: value
            ) {
                return match
            }
        }
        return nil
    }

    private func accessibilityChildren(
        of root: any NSAccessibilityProtocol
    ) -> [any NSAccessibilityProtocol] {
        var children = root.accessibilityChildren() ?? []
        if let window = root as? NSWindow, let contentView = window.contentView {
            children.append(contentView)
        }
        if let view = root as? NSView {
            children.append(contentsOf: view.subviews)
        }
        return children.compactMap { $0 as? any NSAccessibilityProtocol }
    }

    private func makeApplicationBundle() throws -> URL {
        let applicationURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneView-Settings-Test-\(UUID().uuidString).app")
        let contentsURL = applicationURL.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contentsURL, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.oneview.viewer",
                "CFBundleName": "OneView",
                "CFBundlePackageType": "APPL",
            ],
            format: .xml,
            options: 0
        )
        try data.write(to: contentsURL.appendingPathComponent("Info.plist"))
        return applicationURL
    }
}

@MainActor
private final class SettingsWindowWorkspace: DefaultApplicationWorkspace {
    let applicationURL: URL
    let contentTypes: Set<String>
    let extensions: Set<String>

    init(applicationURL: URL, contentTypes: Set<String>, extensions: Set<String>) {
        self.applicationURL = applicationURL
        self.contentTypes = contentTypes
        self.extensions = extensions
    }

    func requestDefaultApplication(at _: URL, toOpen _: UTType) async throws {}

    func requestDefaultApplication(
        at _: URL,
        toOpenContentTypeOfFileAt _: URL
    ) async throws {}

    func urlForApplication(toOpen contentType: UTType) -> URL? {
        contentTypes.contains(contentType.identifier) ? applicationURL : nil
    }

    func urlForApplication(toOpen url: URL) -> URL? {
        extensions.contains(url.pathExtension.lowercased()) ? applicationURL : nil
    }
}
