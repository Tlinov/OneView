import CoreGraphics
@testable import OneView
import Testing

struct RasterWorkingSetPolicyTests {
    @Test func formatPhysicsProduceDifferentSafeTiers() {
        let policy = RasterWorkingSetPolicy(maximumWorkingBytes: 64 * 1024 * 1024)
        let size = CGSize(width: 10000, height: 10000)

        let flat = policy.plan(
            sourcePixelSize: size,
            requestedMaxPixelSize: 10000,
            typeIdentifier: "public.png",
            filenameExtension: "png"
        )
        let raw = policy.plan(
            sourcePixelSize: size,
            requestedMaxPixelSize: 10000,
            typeIdentifier: "public.camera-raw-image",
            filenameExtension: "dng"
        )
        let extendedRange = policy.plan(
            sourcePixelSize: size,
            requestedMaxPixelSize: 10000,
            typeIdentifier: "public.png",
            filenameExtension: "png",
            sourceBitsPerComponent: 16
        )
        let layered = policy.plan(
            sourcePixelSize: size,
            requestedMaxPixelSize: 10000,
            typeIdentifier: "com.adobe.photoshop-image",
            filenameExtension: "psd"
        )

        #expect(flat.effectiveMaxPixelSize > extendedRange.effectiveMaxPixelSize)
        #expect(extendedRange.effectiveMaxPixelSize > raw.effectiveMaxPixelSize)
        #expect(raw.effectiveMaxPixelSize > layered.effectiveMaxPixelSize)
        #expect(flat.reservedWorkingBytes == min(flat.expectedRasterBytes * 2, 64 * 1024 * 1024))
        #expect(raw.reservedWorkingBytes == min(raw.expectedRasterBytes * 4, 64 * 1024 * 1024))
        #expect(layered.reservedWorkingBytes == min(layered.expectedRasterBytes * 6, 64 * 1024 * 1024))
        #expect(flat.reservedWorkingBytes <= 64 * 1024 * 1024)
        #expect(raw.reservedWorkingBytes <= 64 * 1024 * 1024)
        #expect(layered.reservedWorkingBytes <= 64 * 1024 * 1024)

        let uncappedSize = CGSize(width: 1000, height: 1000)
        let uncappedFlat = policy.plan(
            sourcePixelSize: uncappedSize,
            requestedMaxPixelSize: 1000,
            typeIdentifier: "public.png",
            filenameExtension: "png"
        )
        let uncappedRaw = policy.plan(
            sourcePixelSize: uncappedSize,
            requestedMaxPixelSize: 1000,
            typeIdentifier: "public.camera-raw-image",
            filenameExtension: "dng"
        )
        let uncappedLayered = policy.plan(
            sourcePixelSize: uncappedSize,
            requestedMaxPixelSize: 1000,
            typeIdentifier: "com.adobe.photoshop-image",
            filenameExtension: "psd"
        )
        #expect(uncappedFlat.reservedWorkingBytes == uncappedFlat.expectedRasterBytes * 2)
        #expect(uncappedRaw.reservedWorkingBytes == uncappedRaw.expectedRasterBytes * 4)
        #expect(uncappedLayered.reservedWorkingBytes == uncappedLayered.expectedRasterBytes * 6)
    }

    @Test func eightBitBaseWithGainMapReservesSpaceForTheHDRResult() {
        let policy = RasterWorkingSetPolicy(maximumWorkingBytes: 64 * 1024 * 1024)
        func plan(bits: Int, hdr: Bool) -> RasterDecodePlan {
            policy.plan(
                sourcePixelSize: CGSize(width: 8000, height: 6000),
                requestedMaxPixelSize: 6000, typeIdentifier: "public.avif", filenameExtension: "avif",
                sourceBitsPerComponent: bits, decodesToHDR: hdr
            )
        }
        let adaptive = plan(bits: 8, hdr: true)
        #expect(adaptive == plan(bits: 10, hdr: true))
        #expect(adaptive.effectiveMaxPixelSize < plan(bits: 8, hdr: false).effectiveMaxPixelSize)
        #expect(adaptive.reservedWorkingBytes <= policy.maximumWorkingBytes)
    }

    @Test func requestAndSourceEdgesRemainUpperBounds() {
        let policy = RasterWorkingSetPolicy(maximumWorkingBytes: 64 * 1024 * 1024)

        let requested = policy.plan(
            sourcePixelSize: CGSize(width: 800, height: 400),
            requestedMaxPixelSize: 200,
            typeIdentifier: "public.png",
            filenameExtension: "png"
        )
        let source = policy.plan(
            sourcePixelSize: CGSize(width: 120, height: 60),
            requestedMaxPixelSize: 1000,
            typeIdentifier: "public.png",
            filenameExtension: "png"
        )

        #expect(requested.effectiveMaxPixelSize == 200)
        #expect(requested.expectedRasterBytes == 200 * 100 * 4)
        #expect(source.effectiveMaxPixelSize == 120)
        #expect(source.expectedRasterBytes == 120 * 60 * 4)
    }
}
