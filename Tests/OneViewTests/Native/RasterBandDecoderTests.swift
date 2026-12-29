import CoreGraphics
import Foundation
import ImageIO
@testable import OneView
import Testing
import UniformTypeIdentifiers

@Suite(.serialized)
struct RasterBandDecoderTests {
    private let limit = RasterWorkingSetPolicy.standard.maximumWorkingBytes

    @Test func photoshopMatchesNativePixelsAtMultipleScales() throws {
        try withImage(type: "com.adobe.photoshop-image") { url in
            try compare(url, edges: [1024, 2048, 2304, 3072])
        }
    }

    @Test func photoshopUsesThePaddedSampleStrideAcrossBandBoundaries() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).psd")
        defer { try? FileManager.default.removeItem(at: url) }
        for size in [(3444, 2444), (4200, 2800), (3000, 4000), (9000, 1200)] {
            try writeImage(url, type: "com.adobe.photoshop-image", gray: false, size: size)
            try compare(url, edges: [1024, 1536])
        }
    }

    @Test func deepReductionEitherMatchesImageIOOrUsesNativeDecoding() async throws {
        for type in ["com.adobe.photoshop-image", UTType.tiff.identifier] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            try writeImage(url, type: type, gray: false, size: (9000, 1200))
            let metadata = try ImageIOSourceMetadata(url: url, frameIndex: 0)
            #expect(RasterBandPlan(metadata: metadata, edge: 512, maximumWorkingBytes: limit) == nil)
            let decoded = try await ImageIORasterDecoder().decode(url, frameIndex: 0, maxPixelSize: 512)
            try expectSamePixels(decoded.image, reference: reference(url, edge: 512))
            try writeImage(url, type: type, gray: false, size: (9088, 1280))
            try compare(url, edges: [256, 512])
        }
    }

    @Test func grayscaleTIFFMatchesNativePixelsAcrossStripBoundaries() throws {
        try withImage(type: UTType.tiff.identifier, gray: true) { url in
            try compare(url, edges: [1024, 2048, 2304, 4096])
        }
    }

    @Test func colorTIFFKeepsTheOriginalDisplayP3Profile() throws {
        try withImage(type: UTType.tiff.identifier) { url in
            try compare(url, edges: [1536, 3072])
        }
    }

    @Test func ordinaryDecoderHandlesRotationsAndOtherCompression() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeImage(url, type: UTType.tiff.identifier, gray: true, orientation: 6)
        var metadata = try ImageIOSourceMetadata(url: url, frameIndex: 0)
        #expect(RasterBandPlan(metadata: metadata, edge: 2048, maximumWorkingBytes: limit) == nil)
        let rotated = try await ImageIORasterDecoder().decode(url, frameIndex: 0, maxPixelSize: 2048)
        #expect(rotated.image.height == 2048)
        try expectSamePixels(rotated.image, reference: reference(url, edge: 2048))

        try writeImage(url, type: UTType.tiff.identifier, gray: true, compression: 1)
        metadata = try ImageIOSourceMetadata(url: url, frameIndex: 0)
        #expect(RasterBandPlan(metadata: metadata, edge: 2048, maximumWorkingBytes: limit) == nil)
        let decoded = try await ImageIORasterDecoder().decode(url, frameIndex: 0, maxPixelSize: 2048)
        try expectSamePixels(decoded.image, reference: reference(url, edge: 2048))
    }

    @Test func refusesTruncatedAndReplacedSources() throws {
        try withImage(type: UTType.tiff.identifier, gray: true) { url in
            let metadata = try ImageIOSourceMetadata(url: url, frameIndex: 0)
            let plan = try #require(RasterBandPlan(metadata: metadata, edge: 2048, maximumWorkingBytes: limit))
            let original = request(url, edge: 2048)
            let file = try RasterBandFile(original)
            let bands = try TIFFBands(file: file, plan: plan)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 8)
            try handle.close()
            let bitmap = try RasterBandBitmap(width: plan.sampledWidth, height: plan.sampledHeight, pixelBytes: 1)
            #expect(throws: RasterBandError.self) { try bands.decode(0, into: bitmap) }
            try Data([0, 1, 2]).write(to: url, options: .atomic)
            #expect(throws: RasterBandError.self) { try RasterBandFile(original) }
        }
    }

    @Test func packBitsPacketsStayWithinTheirRow() throws {
        func unpack(_ source: [UInt8], count: Int) throws -> [UInt8] {
            var output = [UInt8](repeating: 0, count: count)
            try source.withUnsafeBytes { bytes in
                try output.withUnsafeMutableBytes { try PhotoshopBands.expandRow(bytes, into: $0) }
            }
            return output
        }
        let mixed = try unpack([128, 1, 42, 43, 254, 44, 128], count: 5)
        #expect(mixed == [42, 43, 44, 44, 44])
        let repeated = try unpack([129, 25], count: 128)
        #expect(repeated == [UInt8](repeating: 25, count: 128))
        for invalid: [UInt8] in [[0], [1, 7], [255], [128], [129, 10], [0, 1, 0, 2]] {
            #expect(throws: RasterBandError.self) { try unpack(invalid, count: 1) }
        }
    }

    private func compare(_ url: URL, edges: [Int]) throws {
        let metadata = try ImageIOSourceMetadata(url: url, frameIndex: 0)
        for edge in edges {
            try autoreleasepool {
                let plan = try #require(RasterBandPlan(metadata: metadata, edge: edge, maximumWorkingBytes: limit))
                #expect(plan.workingBytes <= limit)
                #expect(RasterBandPlan(
                    metadata: metadata, edge: edge, maximumWorkingBytes: plan.workingBytes - 1
                ) == nil)
                let source = try ImageIOSourceMetadata.open(url)
                let image = try plan.decode(request(url, edge: edge), source: source)
                try expectSamePixels(image, reference: reference(url, edge: edge))
            }
        }
    }

    private func request(_ url: URL, edge: Int) -> RasterDecodeRequest {
        RasterDecodeRequest(url: url, frameIndex: 0, maxPixelSize: edge, priority: .userInitiated)
    }

    private func reference(_ url: URL, edge: Int) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: edge,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let source = try ImageIOSourceMetadata.open(url)
        return try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary))
    }

    private func expectSamePixels(_ image: CGImage, reference: CGImage) throws {
        try #require(image.width == reference.width && image.height == reference.height)
        try #require(image.bitsPerPixel == reference.bitsPerPixel)
        #expect(image.bitsPerComponent == reference.bitsPerComponent)
        #expect(image.bitmapInfo == reference.bitmapInfo)
        #expect(image.contentHeadroom == reference.contentHeadroom)
        #expect(image.colorSpace?.copyICCData() == reference.colorSpace?.copyICCData())
        let result = try #require(image.dataProvider?.data)
        let original = try #require(reference.dataProvider?.data)
        let length = image.width * image.bitsPerPixel / 8
        let actual = try #require(CFDataGetBytePtr(result))
        let expected = try #require(CFDataGetBytePtr(original))
        let mismatch = withExtendedLifetime((result, original)) {
            (0 ..< image.height).first { row in
                memcmp(actual + row * image.bytesPerRow, expected + row * reference.bytesPerRow, length) != 0
            }
        }
        #expect(mismatch == nil)
    }

    private func withImage(type: String, gray: Bool = false, check: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try writeImage(url, type: type, gray: gray)
        try check(url)
    }

    private func writeImage(
        _ url: URL, type: String, gray: Bool, compression: Int = 5, orientation: Int = 1,
        size: (Int, Int) = (4608, 2656)
    ) throws {
        let (width, height) = size
        let space = try #require(gray ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.displayP3))
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: gray ? 0 : CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 0.14, green: 0.81, blue: 0.36, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setStrokeColor(red: 0.83, green: 0.11, blue: 0.94, alpha: 1)
        context.setLineWidth(3.5)
        for column in stride(from: -height, to: width, by: 31) {
            context.move(to: CGPoint(x: column, y: 0))
            context.addLine(to: CGPoint(x: column + height, y: height))
        }
        context.strokePath()
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
        var properties: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
        if type == UTType.tiff.identifier {
            properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: compression]
        }
        try CGImageDestinationAddImage(destination, #require(context.makeImage()), properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
    }
}
