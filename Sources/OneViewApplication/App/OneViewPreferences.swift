import Foundation
import Observation
import OneView

@MainActor
@Observable
final class OneViewPreferences {
    private enum Key {
        static let prefix = "com.oneview.preferences."
        static let folderNavigationMode = prefix + "folderNavigationMode"
        static let windowBrowsingBehavior = prefix + "windowBrowsingBehavior"
        static let zoomBehavior = prefix + "zoomBehavior"
        static let textViewMode = prefix + "textViewMode"
        static let sourceWindowSize = prefix + "sourceWindowSize"
        static let autoplayAnimations = prefix + "autoplayAnimations"
        static let autoplayVideos = prefix + "autoplayVideos"
        static let svgScriptPolicy = prefix + "svgScriptPolicy"
        static let singleClickTogglesChrome = prefix + "singleClickTogglesChrome"
        static let horizontalSwipeNavigation = prefix + "horizontalSwipeNavigation"
        static let verticalPageSwipeNavigation = prefix + "verticalPageSwipeNavigation"
    }

    private let defaults: UserDefaults?

    var folderNavigationMode: FolderNavigationMode {
        didSet { defaults?.set(folderNavigationMode.rawValue, forKey: Key.folderNavigationMode) }
    }

    var windowBrowsingBehavior: WindowBrowsingBehavior {
        didSet {
            defaults?.set(windowBrowsingBehavior.rawValue, forKey: Key.windowBrowsingBehavior)
        }
    }

    var zoomBehavior: ViewerZoomBehavior {
        didSet { defaults?.set(zoomBehavior.rawValue, forKey: Key.zoomBehavior) }
    }

    var textViewMode: TextDocumentViewMode {
        didSet { defaults?.set(textViewMode.rawValue, forKey: Key.textViewMode) }
    }

    var sourceWindowSize: CGSize? {
        didSet {
            defaults?.set(sourceWindowSize.map { [$0.width, $0.height] }, forKey: Key.sourceWindowSize)
        }
    }

    var autoplayAnimations: Bool {
        didSet { defaults?.set(autoplayAnimations, forKey: Key.autoplayAnimations) }
    }

    var autoplayVideos: Bool {
        didSet { defaults?.set(autoplayVideos, forKey: Key.autoplayVideos) }
    }

    var svgScriptPolicy: SVGScriptPolicy {
        didSet { defaults?.set(svgScriptPolicy.rawValue, forKey: Key.svgScriptPolicy) }
    }

    var singleClickTogglesChrome: Bool {
        didSet {
            defaults?.set(singleClickTogglesChrome, forKey: Key.singleClickTogglesChrome)
        }
    }

    var horizontalSwipeNavigation: Bool {
        didSet {
            defaults?.set(horizontalSwipeNavigation, forKey: Key.horizontalSwipeNavigation)
        }
    }

    var verticalPageSwipeNavigation: Bool {
        didSet {
            defaults?.set(verticalPageSwipeNavigation, forKey: Key.verticalPageSwipeNavigation)
        }
    }

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        textViewMode = defaults?.string(forKey: Key.textViewMode)
            .flatMap(TextDocumentViewMode.init(rawValue:)) ?? .automatic
        let savedSize = defaults?.array(forKey: Key.sourceWindowSize) as? [Double]
        sourceWindowSize = savedSize.flatMap { dimensions in
            guard dimensions.count == 2, dimensions.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
            return CGSize(width: dimensions[0], height: dimensions[1])
        }
        let fallback = ViewerBehaviorSnapshot.defaults
        folderNavigationMode = defaults
            .flatMap { $0.string(forKey: Key.folderNavigationMode) }
            .flatMap(FolderNavigationMode.init(rawValue:))
            ?? fallback.folderNavigationMode
        windowBrowsingBehavior = defaults
            .flatMap { $0.string(forKey: Key.windowBrowsingBehavior) }
            .flatMap(WindowBrowsingBehavior.init(rawValue:))
            ?? fallback.windowBrowsingBehavior
        zoomBehavior = defaults
            .flatMap { $0.string(forKey: Key.zoomBehavior) }
            .flatMap(ViewerZoomBehavior.init(rawValue:))
            ?? fallback.zoomBehavior
        autoplayAnimations = Self.bool(
            in: defaults,
            key: Key.autoplayAnimations,
            fallback: fallback.autoplayAnimations
        )
        autoplayVideos = Self.bool(
            in: defaults,
            key: Key.autoplayVideos,
            fallback: fallback.autoplayVideos
        )
        svgScriptPolicy = defaults
            .flatMap { $0.string(forKey: Key.svgScriptPolicy) }
            .flatMap(SVGScriptPolicy.init(rawValue:))
            ?? fallback.svgScriptPolicy
        singleClickTogglesChrome = Self.bool(
            in: defaults,
            key: Key.singleClickTogglesChrome,
            fallback: fallback.singleClickTogglesChrome
        )
        horizontalSwipeNavigation = Self.bool(
            in: defaults,
            key: Key.horizontalSwipeNavigation,
            fallback: fallback.horizontalSwipeNavigation
        )
        verticalPageSwipeNavigation = Self.bool(
            in: defaults,
            key: Key.verticalPageSwipeNavigation,
            fallback: fallback.verticalPageSwipeNavigation
        )
    }

    var snapshot: ViewerBehaviorSnapshot {
        ViewerBehaviorSnapshot(
            folderNavigationMode: folderNavigationMode,
            windowBrowsingBehavior: windowBrowsingBehavior,
            zoomBehavior: zoomBehavior,
            autoplayAnimations: autoplayAnimations,
            autoplayVideos: autoplayVideos,
            svgScriptPolicy: svgScriptPolicy,
            singleClickTogglesChrome: singleClickTogglesChrome,
            horizontalSwipeNavigation: horizontalSwipeNavigation,
            verticalPageSwipeNavigation: verticalPageSwipeNavigation
        )
    }

    func resetBehavior() {
        textViewMode = .automatic
        sourceWindowSize = nil
        let fallback = ViewerBehaviorSnapshot.defaults
        folderNavigationMode = fallback.folderNavigationMode
        windowBrowsingBehavior = fallback.windowBrowsingBehavior
        zoomBehavior = fallback.zoomBehavior
        autoplayAnimations = fallback.autoplayAnimations
        autoplayVideos = fallback.autoplayVideos
        svgScriptPolicy = fallback.svgScriptPolicy
        singleClickTogglesChrome = fallback.singleClickTogglesChrome
        horizontalSwipeNavigation = fallback.horizontalSwipeNavigation
        verticalPageSwipeNavigation = fallback.verticalPageSwipeNavigation
    }

    private static func bool(in defaults: UserDefaults?, key: String, fallback: Bool) -> Bool {
        guard let value = defaults?.object(forKey: key) as? Bool else { return fallback }
        return value
    }
}
