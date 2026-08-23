package enum WindowBrowsingBehavior: String, CaseIterable, Codable {
    case keepSize
    case fitEachFile
}

package enum ViewerZoomBehavior: String, CaseIterable, Codable {
    case windowThenCanvas
    case canvasOnly
}

/// Immutable input captured at the start of asynchronous viewer work.
/// Live behavior remains owned by `OneViewPreferences`.
package struct ViewerBehaviorSnapshot: Equatable {
    package let folderNavigationMode: FolderNavigationMode
    package let windowBrowsingBehavior: WindowBrowsingBehavior
    package let zoomBehavior: ViewerZoomBehavior
    package let autoplayAnimations: Bool
    package let autoplayVideos: Bool
    package let svgScriptPolicy: SVGScriptPolicy
    package let singleClickTogglesChrome: Bool
    package let horizontalSwipeNavigation: Bool
    package let verticalPageSwipeNavigation: Bool

    package init(
        folderNavigationMode: FolderNavigationMode,
        windowBrowsingBehavior: WindowBrowsingBehavior,
        zoomBehavior: ViewerZoomBehavior,
        autoplayAnimations: Bool,
        autoplayVideos: Bool,
        svgScriptPolicy: SVGScriptPolicy,
        singleClickTogglesChrome: Bool,
        horizontalSwipeNavigation: Bool,
        verticalPageSwipeNavigation: Bool
    ) {
        self.folderNavigationMode = folderNavigationMode
        self.windowBrowsingBehavior = windowBrowsingBehavior
        self.zoomBehavior = zoomBehavior
        self.autoplayAnimations = autoplayAnimations
        self.autoplayVideos = autoplayVideos
        self.svgScriptPolicy = svgScriptPolicy
        self.singleClickTogglesChrome = singleClickTogglesChrome
        self.horizontalSwipeNavigation = horizontalSwipeNavigation
        self.verticalPageSwipeNavigation = verticalPageSwipeNavigation
    }

    package static let defaults = Self(
        folderNavigationMode: .systemAssignments,
        windowBrowsingBehavior: .fitEachFile,
        zoomBehavior: .windowThenCanvas,
        autoplayAnimations: true,
        autoplayVideos: false,
        svgScriptPolicy: .isolated,
        singleClickTogglesChrome: true,
        horizontalSwipeNavigation: true,
        verticalPageSwipeNavigation: true
    )
}
