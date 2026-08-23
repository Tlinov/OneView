@preconcurrency import AVFoundation
import CoreGraphics
import Foundation

struct PassiveVideoPoster: @unchecked Sendable {
    let image: CGImage
    let sourceSize: CGSize
    let formatName: String
}

protocol PassiveVideoPosterRendering: Sendable {
    func renderPoster(
        _ request: OneViewPassivePreviewRequest
    ) async throws -> PassiveVideoPoster
}

/// A video contributes one still poster to passive embedding. No AVPlayer or
/// playback timeline exists in this owner.
struct AVFoundationVideoPosterRenderer: PassiveVideoPosterRendering {
    func renderPoster(
        _ request: OneViewPassivePreviewRequest
    ) async throws -> PassiveVideoPoster {
        let source = try await VideoSourcePreparation.loadWithinReservation(
            request.fileURL
        )
        try Task.checkCancellation()

        let generator = AVAssetImageGenerator(asset: source.asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(
            width: request.maximumPixelDimension,
            height: request.maximumPixelDimension
        )
        let generated = try await generator.image(at: .zero)
        let image = generated.image
        try Task.checkCancellation()
        return PassiveVideoPoster(
            image: image,
            sourceSize: source.pixelSize,
            formatName: request.fileURL.pathExtension.uppercased()
        )
    }
}
