import AppKit
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
@testable import OneView
@preconcurrency import PDFKit
import Testing
@preconcurrency import WebKit

@Suite(
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["ONEVIEW_FIDELITY_EVIDENCE"] == "1")
)
struct PresentationFidelityVideoEvidenceTests {
    @Test func AVFoundationKeepsColorTimeTransformCaptionsAndAudioSync() async throws {
        let sdrURL = try fixtureURL(
            "video-fidelity-sdr-vfr-rotated-captioned",
            extension: "mov"
        )
        let sdr = AVURLAsset(url: sdrURL)
        let video = try #require(try await sdr.loadTracks(withMediaType: .video).first)
        let audio = try #require(try await sdr.loadTracks(withMediaType: .audio).first)
        let captionTrack = try #require(try await sdr.loadTracks(withMediaType: .text).first)

        try await verifySDRFormatAndTransform(video: video, audio: audio)
        try verifyCaption(asset: sdr, track: captionTrack)
        try verifyVariableFrameRate(asset: sdr, track: video)
        try await verifyHDRVideo()
    }

    private func verifySDRFormatAndTransform(
        video: AVAssetTrack,
        audio: AVAssetTrack
    ) async throws {
        let transform = try await video.load(.preferredTransform)
        #expect(abs(transform.a) < 0.001)
        #expect(abs(abs(transform.b) - 1) < 0.001)
        #expect(abs(abs(transform.c) - 1) < 0.001)
        #expect(abs(transform.d) < 0.001)

        let videoRange = try await video.load(.timeRange)
        let audioRange = try await audio.load(.timeRange)
        #expect(abs(CMTimeGetSeconds(videoRange.start) - CMTimeGetSeconds(audioRange.start)) < 0.001)
        #expect(abs(CMTimeGetSeconds(videoRange.duration) - CMTimeGetSeconds(audioRange.duration)) <= 0.08)
        let sdrDescriptions = try await video.load(.formatDescriptions)
        let sdrDescription = try #require(sdrDescriptions.first)
        let sdrExtensions = try #require(
            CMFormatDescriptionGetExtensions(sdrDescription) as? [String: Any]
        )
        #expect(sdrExtensions[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String ==
            kCMFormatDescriptionColorPrimaries_ITU_R_709_2 as String)
        #expect(sdrExtensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String ==
            kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String)
    }

    private func verifyCaption(asset: AVAsset, track: AVAssetTrack) throws {
        let captionReader = try AVAssetReader(asset: asset)
        let captionOutput = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        #expect(captionReader.canAdd(captionOutput))
        captionReader.add(captionOutput)
        #expect(captionReader.startReading())
        var captionPayloads: [TimedCaption] = []
        while let buffer = captionOutput.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(buffer) > 0,
                  let block = CMSampleBufferGetDataBuffer(buffer)
            else { continue }
            let byteCount = CMBlockBufferGetDataLength(block)
            var data = Data(count: byteCount)
            let copyStatus = data.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(
                    block,
                    atOffset: 0,
                    dataLength: byteCount,
                    destination: bytes.baseAddress!
                )
            }
            #expect(copyStatus == kCMBlockBufferNoErr)
            captionPayloads.append(TimedCaption(
                time: CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(buffer)),
                duration: CMTimeGetSeconds(CMSampleBufferGetDuration(buffer)),
                data: data
            ))
        }
        let authoredCaption = try #require(captionPayloads.first {
            $0.data.range(of: Data("OneView subtitle".utf8)) != nil
        })
        #expect(abs(authoredCaption.time - 0.04) < 0.001)
        #expect(abs(authoredCaption.duration - 0.14) < 0.001)
    }

    private func verifyVariableFrameRate(asset: AVAsset, track: AVAssetTrack) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        #expect(reader.canAdd(output))
        reader.add(output)
        #expect(reader.startReading())
        var timestamps: [Double] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(buffer) > 0 else { continue }
            let time = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(buffer))
            if time.isFinite { timestamps.append(time) }
        }
        #expect(reader.status == .completed)
        #expect(timestamps.count == 3)
        timestamps.sort()
        let deltas = zip(timestamps.dropFirst(), timestamps).map(-)
        #expect(deltas.count == 2)
        #expect(abs(deltas[0] - deltas[1]) > 0.05)
    }

    private func verifyHDRVideo() async throws {
        let hdrURL = try fixtureURL("video-fidelity-hlg", extension: "mov")
        let hdr = AVURLAsset(url: hdrURL)
        let hdrTrack = try #require(try await hdr.loadTracks(withMediaType: .video).first)
        let hdrDescriptions = try await hdrTrack.load(.formatDescriptions)
        let hdrDescription = try #require(hdrDescriptions.first)
        #expect(CMFormatDescriptionGetMediaSubType(hdrDescription) == kCMVideoCodecType_HEVC)
        let hdrExtensions = try #require(
            CMFormatDescriptionGetExtensions(hdrDescription) as? [String: Any]
        )
        #expect(hdrExtensions["BitsPerComponent"] as? Int == 10)
        #expect(hdrExtensions[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String ==
            kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String)
        #expect(hdrExtensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String ==
            kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
        let hdrCharacteristics = try await hdrTrack.load(.mediaCharacteristics)
        #expect(hdrCharacteristics.contains(.containsHDRVideo))
    }
}

private struct TimedCaption {
    let time: Double
    let duration: Double
    let data: Data
}
