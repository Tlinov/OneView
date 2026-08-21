import Foundation

/// Кадровый канал анимации: тики кадров публикуются сюда, а не в `ViewerModel.state`,
/// поэтому каждый кадр перерисовывает только канву и навигатор кадров — не весь экран.
@MainActor
final class AnimationPlayback: ObservableObject {
    @Published private(set) var frame: DecodedImage?
    @Published private(set) var targetFrameIndex = 0
    @Published private(set) var isPlaying = true

    var frameIndex: Int {
        frame?.frameIndex ?? 0
    }

    func accept(frame: DecodedImage) {
        self.frame = frame
        targetFrameIndex = frame.frameIndex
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
