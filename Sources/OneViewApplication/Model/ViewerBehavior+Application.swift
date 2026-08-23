import OneView

extension ViewerModel {
    var behavior: ViewerBehaviorSnapshot {
        preferences.snapshot
    }
}
