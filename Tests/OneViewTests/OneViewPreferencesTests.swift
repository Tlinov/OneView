import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing

@MainActor
struct OneViewPreferencesTests {
    @Test func usesApprovedDefaultsWhenNothingWasSaved() throws {
        try withDefaults { defaults in
            let preferences = OneViewPreferences(defaults: defaults)

            #expect(preferences.snapshot == .defaults)
        }
    }

    @Test func savesEveryBehaviorChangeImmediately() throws {
        try withDefaults { defaults in
            let preferences = OneViewPreferences(defaults: defaults)
            preferences.folderNavigationMode = .allSupported
            preferences.windowBrowsingBehavior = .keepSize
            preferences.zoomBehavior = .canvasOnly
            preferences.autoplayAnimations = false
            preferences.autoplayVideos = true
            preferences.svgScriptPolicy = .disabled
            preferences.singleClickTogglesChrome = false
            preferences.horizontalSwipeNavigation = false
            preferences.verticalPageSwipeNavigation = false

            let reloaded = OneViewPreferences(defaults: defaults)
            #expect(reloaded.snapshot == ViewerBehaviorSnapshot(
                folderNavigationMode: .allSupported,
                windowBrowsingBehavior: .keepSize,
                zoomBehavior: .canvasOnly,
                autoplayAnimations: false,
                autoplayVideos: true,
                svgScriptPolicy: .disabled,
                singleClickTogglesChrome: false,
                horizontalSwipeNavigation: false,
                verticalPageSwipeNavigation: false
            ))
        }
    }

    @Test func damagedValuesReturnToTheirOwnDefaults() throws {
        try withDefaults { defaults in
            defaults.set(
                "future-mode",
                forKey: "com.oneview.preferences.folderNavigationMode"
            )
            defaults.set(
                ["not": "a boolean"],
                forKey: "com.oneview.preferences.autoplayVideos"
            )
            defaults.set(
                "future-policy",
                forKey: "com.oneview.preferences.svgScriptPolicy"
            )

            let preferences = OneViewPreferences(defaults: defaults)

            #expect(preferences.folderNavigationMode == .systemAssignments)
            #expect(!preferences.autoplayVideos)
            #expect(preferences.svgScriptPolicy == .isolated)
        }
    }

    @Test func resetRestoresBehaviorAndLeavesUnrelatedStateAlone() throws {
        try withDefaults { defaults in
            defaults.set("finder-owned", forKey: "external.application.assignment")
            let preferences = OneViewPreferences(defaults: defaults)
            preferences.folderNavigationMode = .sameCategory
            preferences.windowBrowsingBehavior = .keepSize
            preferences.zoomBehavior = .canvasOnly
            preferences.autoplayAnimations = false
            preferences.autoplayVideos = true
            preferences.svgScriptPolicy = .disabled
            preferences.singleClickTogglesChrome = false
            preferences.horizontalSwipeNavigation = false
            preferences.verticalPageSwipeNavigation = false

            preferences.resetBehavior()

            #expect(preferences.snapshot == .defaults)
            #expect(defaults.string(forKey: "external.application.assignment") == "finder-owned")
        }
    }

    private func withDefaults(
        _ operation: (UserDefaults) throws -> Void
    ) throws {
        let suite = "oneview-preferences-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        try operation(defaults)
    }
}
