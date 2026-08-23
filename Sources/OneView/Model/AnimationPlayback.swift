import Foundation

/// Кадровый канал анимации: тики кадров публикуются сюда, а не в `ViewerModel.state`,
/// поэтому каждый кадр перерисовывает только канву и навигатор кадров — не весь экран.
@MainActor
package final class AnimationPlayback: ObservableObject {
    @Published package private(set) var frame: RasterFrame?
    @Published package private(set) var targetFrameIndex = 0
    @Published package private(set) var isPlaying = true

    package var frameIndex: Int {
        frame?.index ?? 0
    }

    package func accept(frame: RasterFrame) {
        self.frame = frame
        targetFrameIndex = frame.index
    }

    package func retarget(_ index: Int) {
        targetFrameIndex = index
    }

    package func setPlaying(_ playing: Bool) {
        guard isPlaying != playing else { return }
        isPlaying = playing
    }
}
