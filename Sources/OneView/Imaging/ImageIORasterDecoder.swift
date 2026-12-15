import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ImageIORasterDecoder: RasterDecoder {
    private let memoryBudget: PresentationMemoryBudget
    private let workingSetPolicy: RasterWorkingSetPolicy

    init(
        memoryBudget: PresentationMemoryBudget = .shared,
        workingSetPolicy: RasterWorkingSetPolicy = .standard
    ) {
        self.memoryBudget = memoryBudget
        self.workingSetPolicy = workingSetPolicy
    }

    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode {
        try await decode(RasterDecodeRequest(
            url: url,
            frameIndex: frameIndex,
            maxPixelSize: maxPixelSize,
            priority: Task.currentPriority
        ))
    }

    func decode(_ request: RasterDecodeRequest) async throws -> RasterDecode {
        try Task.checkCancellation()
        try Self.requireFingerprint(request.expectedFingerprint, at: request.url)
        let metadata = try PresentationInstrumentation.measure("PrepareSource") {
            try autoreleasepool {
                try ImageIOSourceMetadata(url: request.url, frameIndex: request.frameIndex)
            }
        }
        try Self.requireFingerprint(request.expectedFingerprint, at: request.url)
        let plan = workingSetPolicy.plan(
            sourcePixelSize: metadata.pixelSize,
            requestedMaxPixelSize: request.maxPixelSize,
            typeIdentifier: metadata.typeIdentifier,
            filenameExtension: request.url.pathExtension,
            sourceBitsPerComponent: metadata.bitsPerComponent,
            decodesToHDR: metadata.decodesToHDR
        )
        return try await memoryBudget.withReservation(
            cost: plan.reservedWorkingBytes,
            priority: .init(taskPriority: request.priority)
        ) {
            try Task.checkCancellation()
            try Self.requireFingerprint(request.expectedFingerprint, at: request.url)
            let decoded = try autoreleasepool {
                try Self.decodeSynchronously(request, metadata: metadata, maxPixelSize: plan.effectiveMaxPixelSize)
            }
            try Self.requireFingerprint(request.expectedFingerprint, at: request.url)
            try Task.checkCancellation()
            return decoded
        }
    }

    private static func decodeSynchronously(
        _ request: RasterDecodeRequest,
        metadata: ImageIOSourceMetadata,
        maxPixelSize: Int
    ) throws -> RasterDecode {
        let source = try ImageIOSourceMetadata.open(request.url)
        try requireFingerprint(request.expectedFingerprint, at: request.url)
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if metadata.decodesToHDR {
            options[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToHDR
        }
        let image = try PresentationInstrumentation.measure("FirstExactFrame") {
            guard let image = CGImageSourceCreateThumbnailAtIndex(
                source, request.frameIndex, options as CFDictionary
            ) else {
                throw PresentationPreparationError.renderingFailed
            }
            return image
        }

        let size = metadata.pixelSize == .zero
            ? CGSize(width: image.width, height: image.height)
            : metadata.pixelSize
        let format = metadata.typeIdentifier.flatMap(UTType.init)?.preferredFilenameExtension
        return RasterDecode(
            container: RasterContainer(
                sourceGeometry: .pixels(size),
                formatName: (format ?? request.url.pathExtension).uppercased(),
                frameCount: metadata.frameCount,
                temporalModel: metadata.temporalModel,
                colorMetadata: RasterColorMetadata(
                    colorSpaceName: image.colorSpace?.name as String?,
                    bitsPerComponent: image.bitsPerComponent,
                    usesExtendedRange: image.contentHeadroom > 1
                )
            ),
            frame: RasterFrame(image: image, index: request.frameIndex, duration: metadata.duration),
            effectiveMaxPixelSize: max(image.width, image.height)
        )
    }

    private static func requireFingerprint(_ expected: String, at url: URL) throws {
        guard FileContentFingerprint.make(for: url) == expected else {
            throw PresentationPreparationError.sourceChangedDuringPreparation
        }
    }
}
