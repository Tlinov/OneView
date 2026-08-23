enum WindowBrowsingBehavior: String, CaseIterable, Codable {
    case keepSize
    case fitEachFile
}

enum ViewerZoomBehavior: String, CaseIterable, Codable {
    case windowThenCanvas
    case canvasOnly
}

/// Immutable input captured at the start of asynchronous viewer work.
/// Live behavior remains owned by `OneViewPreferences`.
struct ViewerBehaviorSnapshot: Equatable {
    let folderNavigationMode: FolderNavigationMode
    let windowBrowsingBehavior: WindowBrowsingBehavior
    let zoomBehavior: ViewerZoomBehavior
    let autoplayAnimations: Bool
    let autoplayVideos: Bool
    let svgScriptPolicy: SVGScriptPolicy
    let singleClickTogglesChrome: Bool
    let horizontalSwipeNavigation: Bool
    let verticalPageSwipeNavigation: Bool

    static let defaults = Self(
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

extension ViewerModel {
    var behavior: ViewerBehaviorSnapshot {
        preferences.snapshot
    }
}
