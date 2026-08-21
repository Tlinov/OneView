import Foundation
@testable import Imagen
import Testing

@MainActor
struct ImagenPreferencesTests {
    @Test func usesApprovedDefaultsWhenNothingWasSaved() throws {
        try withDefaults { defaults in
            let preferences = ImagenPreferences(defaults: defaults)

            #expect(preferences.snapshot == .defaults)
        }
    }

    @Test func savesEveryBehaviorChangeImmediately() throws {
        try withDefaults { defaults in
            let preferences = ImagenPreferences(defaults: defaults)
            preferences.folderNavigationMode = .allSupported
            preferences.windowBrowsingBehavior = .keepSize
            preferences.zoomBehavior = .canvasOnly
            preferences.autoplayAnimations = false
            preferences.autoplayVideos = true
            preferences.singleClickTogglesChrome = false
            preferences.horizontalSwipeNavigation = false
            preferences.verticalPageSwipeNavigation = false

            let reloaded = ImagenPreferences(defaults: defaults)
            #expect(reloaded.snapshot == ViewerBehaviorSnapshot(
                folderNavigationMode: .allSupported,
                windowBrowsingBehavior: .keepSize,
                zoomBehavior: .canvasOnly,
                autoplayAnimations: false,
                autoplayVideos: true,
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
                forKey: "com.imagen.preferences.folderNavigationMode"
            )
            defaults.set(
                ["not": "a boolean"],
                forKey: "com.imagen.preferences.autoplayVideos"
            )

            let preferences = ImagenPreferences(defaults: defaults)

            #expect(preferences.folderNavigationMode == .systemAssignments)
            #expect(!preferences.autoplayVideos)
        }
    }

    @Test func resetRestoresBehaviorAndLeavesUnrelatedStateAlone() throws {
        try withDefaults { defaults in
            defaults.set("finder-owned", forKey: "external.application.assignment")
            let preferences = ImagenPreferences(defaults: defaults)
            preferences.folderNavigationMode = .sameCategory
            preferences.windowBrowsingBehavior = .keepSize
            preferences.zoomBehavior = .canvasOnly
            preferences.autoplayAnimations = false
            preferences.autoplayVideos = true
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
        let suite = "imagen-preferences-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        try operation(defaults)
    }
}
