import Foundation
import OneView

struct ViewerWindowMorphTimingPolicy {
    private let minimumDuration: TimeInterval = 0.18
    private let durationPerDoubling: TimeInterval = 0.09
    private let maximumDuration: TimeInterval = 0.46

    func duration(from sourceFrame: CGRect, to targetFrame: CGRect) -> TimeInterval {
        guard let widthDistance = relativeDistance(
            from: sourceFrame.width,
            to: targetFrame.width
        ), let heightDistance = relativeDistance(
            from: sourceFrame.height,
            to: targetFrame.height
        ) else { return minimumDuration }

        let relativeDistance = max(widthDistance, heightDistance)
        return min(
            minimumDuration + relativeDistance * durationPerDoubling,
            maximumDuration
        )
    }

    private func relativeDistance(from source: CGFloat, to target: CGFloat) -> Double? {
        guard source.isFinite, target.isFinite, source > 0, target > 0 else { return nil }
        return abs(log2(Double(target / source)))
    }
}
