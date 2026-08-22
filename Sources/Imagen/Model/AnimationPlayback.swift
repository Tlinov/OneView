import Foundation

/// Кадровый канал анимации: тики кадров публикуются сюда, а не в `ViewerModel.state`,
/// поэтому каждый кадр перерисовывает только канву и навигатор кадров — не весь экран.
@MainActor
final class AnimationPlayback: ObservableObject {
    @Published private(set) var frame: RasterFrame?
    @Published private(set) var targetFrameIndex = 0
    @Published private(set) var isPlaying = true

    var frameIndex: Int {
        frame?.index ?? 0
    }

    func accept(frame: RasterFrame) {
        self.frame = frame
        targetFrameIndex = frame.index
    }

    func retarget(_ index: Int) {
        targetFrameIndex = index
    }

    func setPlaying(_ playing: Bool) {
        guard isPlaying != playing else { return }
        isPlaying = playing
    }

    func reset(isPlaying: Bool = true) {
        frame = nil
        targetFrameIndex = 0
        self.isPlaying = isPlaying
    }
}
