@preconcurrency import AVFoundation
import CoreVideo
import Foundation
@testable import Imagen
import Testing

struct VideoPlaybackControllerTests {
    @MainActor
    @Test func loadsSeeksAndControlsANativeVideo() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-video-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await writeVideo(to: url)

        let playback = try await VideoPlaybackController.load(url)

        #expect(playback.pixelSize == CGSize(width: 64, height: 48))
        #expect(playback.duration >= 0.19)
        playback.seek(to: 0.1)
        #expect(abs(playback.currentTime - 0.1) < 0.001)
        playback.previewSeek(to: 0.04)
        playback.previewSeek(to: 0.08)
        playback.acceptObservedTime(0.01)
        #expect(abs(playback.currentTime - 0.08) < 0.001)
        playback.acceptPlaybackEnded()
        #expect(abs(playback.currentTime - 0.08) < 0.001)
        playback.commitPreviewSeek()
        #expect(abs(playback.currentTime - 0.08) < 0.001)
        playback.acceptObservedTime(0.02)
        #expect(abs(playback.currentTime - 0.02) < 0.001)
        playback.acceptPlaybackEnded()
        #expect(abs(playback.currentTime - playback.duration) < 0.001)
        playback.play()
        #expect(playback.isPlaying)
        NotificationCenter.default.post(
            name: .AVPlayerItemDidPlayToEndTime,
            object: playback.player.currentItem
        )
        #expect(!playback.isPlaying)
        #expect(abs(playback.currentTime - playback.duration) < 0.001)
        playback.pause()
        #expect(!playback.isPlaying)
        playback.invalidate()
    }

    private func writeVideo(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: 64,
                AVVideoHeightKey: 48,
            ]
        )
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 64,
                kCVPixelBufferHeightKey as String: 48,
            ]
        )
        guard writer.canAdd(input) else { throw VideoFixtureError.unavailable }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? VideoFixtureError.unavailable }
        writer.startSession(atSourceTime: .zero)

        for frame in 0 ..< 2 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(1))
            }
            guard let buffer = pixelBuffer(color: UInt8(80 + frame * 80)),
                  adaptor.append(
                      buffer,
                      withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10)
                  )
            else {
                throw writer.error ?? VideoFixtureError.unavailable
            }
        }

        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 2, timescale: 10))
        await withCheckedContinuation { continuation in
            writer.finishWriting { continuation.resume() }
        }
        guard writer.status == .completed else {
            throw writer.error ?? VideoFixtureError.unavailable
        }
    }

    private func pixelBuffer(color: UInt8) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            64,
            48,
            kCVPixelFormatType_32BGRA,
            nil,
            &buffer
        )
        guard status == kCVReturnSuccess, let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let address = CVPixelBufferGetBaseAddress(buffer) {
            memset(address, Int32(color), CVPixelBufferGetDataSize(buffer))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }
}

private enum VideoFixtureError: Error {
    case unavailable
}
