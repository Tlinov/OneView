import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import CoreText
import Foundation
import ImageIO
@testable import OneView
@preconcurrency import PDFKit
import Testing
import UniformTypeIdentifiers
@preconcurrency import WebKit

@Suite(
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["ONEVIEW_FIDELITY_EVIDENCE"] == "1")
)
struct PresentationFidelityRasterEvidenceTests {
    @Test func colorAlphaOrientationBackingScaleLargeSourceAndRasterTimeStayExact() async throws {
        let p3URL = try makeDisplayP3AlphaPNG()
        let oriented = try makeOrientedJPEG()
        let large = try makeSparse100MPTIFF()
        let apng = try makeAnimatedRaster(type: .png, delay: 0.08)
        let webP = try fixtureURL("raster-fidelity-animated", extension: "webp")
        defer {
            for url in [p3URL, oriented, large, apng] {
                try? FileManager.default.removeItem(at: url)
            }
        }
        let decoder = ImageIORasterDecoder()

        let p3Decode = try await decoder.decode(p3URL, frameIndex: 0, maxPixelSize: 2)
        #expect(p3Decode.image.colorSpace?.name == CGColorSpace.displayP3)
        #expect(p3Decode.container.colorMetadata.colorSpaceName == CGColorSpace.displayP3 as String)
        let p3Alpha = try alphaBytes(of: p3Decode.image)
        #expect(p3Alpha == [255, 0])

        let orientedDecode = try await decoder.decode(oriented, frameIndex: 0, maxPixelSize: 40)
        #expect(orientedDecode.sourceGeometry == .pixels(CGSize(width: 20, height: 40)))
        #expect(orientedDecode.image.width == 20)
        #expect(orientedDecode.image.height == 40)

        let oneX = try render(p3Decode.image, logicalSize: CGSize(width: 2, height: 1), scale: 1)
        let twoX = try render(p3Decode.image, logicalSize: CGSize(width: 2, height: 1), scale: 2)
        #expect(oneX.width == 2)
        #expect(oneX.height == 1)
        #expect(twoX.width == 4)
        #expect(twoX.height == 2)
        let oneXAlpha = try alphaBytes(of: oneX)
        let twoXAlpha = try alphaBytes(of: twoX)
        #expect(oneXAlpha.first == 255)
        #expect(twoXAlpha.first == 255)

        let largeDecode = try await decoder.decode(large, frameIndex: 0, maxPixelSize: 512)
        #expect(largeDecode.sourceGeometry == .pixels(CGSize(width: 10000, height: 10000)))
        #expect(max(largeDecode.image.width, largeDecode.image.height) == 512)
        #expect(largeDecode.effectiveMaxPixelSize == 512)

        let apngDecode = try await decoder.decode(apng, frameIndex: 1, maxPixelSize: 64)
        #expect(apngDecode.frameCount == 2)
        #expect(abs((apngDecode.frameDuration ?? 0) - 0.08) < 0.001)
        let webPDecode = try await decoder.decode(webP, frameIndex: 1, maxPixelSize: 64)
        #expect(webPDecode.frameCount == 2)
        #expect(abs((webPDecode.frameDuration ?? 0) - 0.09) < 0.001)
    }

    @Test func adaptiveGainMapAndHLGCarryTheirAuthoredDynamicRange() async throws {
        let gainMapURL = try fixtureURL("raster-fidelity-gain-map", extension: "avif")
        let gainMapData = try Data(contentsOf: gainMapURL, options: .mappedIfSafe)
        #expect(gainMapData.range(of: Data("tmap".utf8)) != nil)
        #expect(gainMapData.range(of: Data("GMap".utf8)) != nil)
        let gainMapSource = try #require(CGImageSourceCreateWithURL(gainMapURL as CFURL, nil))
        let gainProperties = try #require(
            CGImageSourceCopyPropertiesAtIndex(gainMapSource, 0, nil) as? [String: Any]
        )
        #expect((gainProperties["Headroom"] as? NSNumber)?.doubleValue ?? 0 > 1)
        let gainDecode = try await ImageIORasterDecoder().decode(
            gainMapURL,
            frameIndex: 0,
            maxPixelSize: 32
        )
        #expect(gainDecode.container.colorMetadata.bitsPerComponent == 10)
        #expect(gainDecode.container.colorMetadata.usesExtendedRange)
        #expect(gainDecode.image.contentHeadroom > 1)
        #expect(gainDecode.image.colorSpace?.name == CGColorSpace.itur_2100_PQ)
        #expect(max(gainDecode.image.width, gainDecode.image.height) == 32)

        let hlgURL = try fixtureURL("raster-fidelity-hlg", extension: "avif")
        let hlgDecode = try await ImageIORasterDecoder().decode(
            hlgURL,
            frameIndex: 0,
            maxPixelSize: 64
        )
        #expect(hlgDecode.image.contentHeadroom > 1)
        #expect(hlgDecode.image.colorSpace?.name == CGColorSpace.itur_2100_HLG)
        #expect(hlgDecode.container.colorMetadata.bitsPerComponent == 10)
    }

    private func makeDisplayP3AlphaPNG() throws -> URL {
        let url = temporaryURL(extension: "png")
        let bytes = Data([255, 0, 0, 255, 0, 255, 0, 0])
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let image = try #require(CGImage(
            width: 2,
            height: 1,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: 8,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ))
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw PresentationPreparationError.renderingFailed
        }
        return url
    }

    private func makeOrientedJPEG() throws -> URL {
        let url = temporaryURL(extension: "jpg")
        let image = try solidImage(width: 40, height: 20, color: .systemOrange)
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ))
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImagePropertyOrientation: 6] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            throw PresentationPreparationError.renderingFailed
        }
        return url
    }

    private func makeAnimatedRaster(type: UTType, delay: Double) throws -> URL {
        let url = temporaryURL(extension: type.preferredFilenameExtension ?? "image")
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL,
            type.identifier as CFString,
            2,
            nil
        ))
        let properties: [CFString: Any] = [
            kCGImagePropertyPNGDictionary: [
                kCGImagePropertyAPNGUnclampedDelayTime: delay,
            ],
        ]
        try CGImageDestinationAddImage(
            destination,
            solidImage(width: 40, height: 24, color: .systemRed),
            properties as CFDictionary
        )
        try CGImageDestinationAddImage(
            destination,
            solidImage(width: 40, height: 24, color: .systemBlue),
            properties as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            throw PresentationPreparationError.renderingFailed
        }
        return url
    }

    private func makeSparse100MPTIFF() throws -> URL {
        let width: UInt32 = 10000
        let height: UInt32 = 10000
        let rowBytes = Int((width + 7) / 8)
        let pixelBytes = rowBytes * Int(height)
        let entryCount: UInt16 = 9
        let dataOffset = UInt32(8 + 2 + Int(entryCount) * 12 + 4)
        var header = Data()
        header.append(contentsOf: [0x49, 0x49])
        header.appendLittleEndian(UInt16(42))
        header.appendLittleEndian(UInt32(8))
        header.appendLittleEndian(entryCount)
        header.appendTIFFEntry(tag: 256, type: 4, count: 1, value: width)
        header.appendTIFFEntry(tag: 257, type: 4, count: 1, value: height)
        header.appendTIFFEntry(tag: 258, type: 3, count: 1, value: 1)
        header.appendTIFFEntry(tag: 259, type: 3, count: 1, value: 1)
        header.appendTIFFEntry(tag: 262, type: 3, count: 1, value: 1)
        header.appendTIFFEntry(tag: 273, type: 4, count: 1, value: dataOffset)
        header.appendTIFFEntry(tag: 277, type: 3, count: 1, value: 1)
        header.appendTIFFEntry(tag: 278, type: 4, count: 1, value: height)
        header.appendTIFFEntry(tag: 279, type: 4, count: 1, value: UInt32(pixelBytes))
        header.appendLittleEndian(UInt32(0))
        #expect(header.count == Int(dataOffset))

        let url = temporaryURL(extension: "tiff")
        try header.write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(dataOffset) + UInt64(pixelBytes))
        try handle.close()
        return url
    }

    private func render(_ image: CGImage, logicalSize: CGSize, scale: CGFloat) throws -> CGImage {
        let width = Int(logicalSize.width * scale)
        let height = Int(logicalSize.height * scale)
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.scaleBy(x: scale, y: scale)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(origin: .zero, size: logicalSize))
        return try #require(context.makeImage())
    }

    private func alphaBytes(of image: CGImage) throws -> [UInt8] {
        let bytesPerRow = image.width * 4
        var data = Data(count: bytesPerRow * image.height)
        let rendered = data.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard rendered else { throw PresentationPreparationError.renderingFailed }
        return stride(from: 3, to: data.count, by: 4).map { data[$0] }
    }

    private func solidImage(width: Int, height: Int, color: NSColor) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    private func temporaryURL(extension pathExtension: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-raster-fidelity-\(UUID().uuidString)")
            .appendingPathExtension(pathExtension)
    }
}

@Suite(
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["ONEVIEW_FIDELITY_EVIDENCE"] == "1")
)
struct PresentationFidelityPDFEvidenceTests {
    @MainActor
    @Test func rotatedPageKeepsItsAuthoredPDFKitGeometry() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-rotated-fidelity-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let document = PDFDocument()
        let image = NSImage(size: CGSize(width: 300, height: 500))
        image.lockFocus()
        NSColor.white.setFill()
        NSBezierPath(rect: CGRect(x: 0, y: 0, width: 300, height: 500)).fill()
        image.unlockFocus()
        let page = try #require(PDFPage(image: image))
        page.rotation = 90
        document.insert(page, at: 0)
        #expect(document.write(to: url))

        let source = try await PDFPreparedSource.load(url)
        #expect(source.pageCount == 1)
        #expect(source.firstPageGeometry == .points(CGSize(width: 500, height: 300)))
        let loaded = try #require(PDFDocument(url: url))
        #expect(loaded.page(at: 0)?.rotation == 90)
    }
}

@Suite(
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["ONEVIEW_FIDELITY_EVIDENCE"] == "1")
)
struct PresentationFidelitySVGEmbeddedFontTests {
    @MainActor
    @Test func isolatedWebKitLoadsAnEmbeddedFontBeforeTheExactFrame() async throws {
        let svg = try makeEmbeddedFontFixture()
        let directory = svg.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        let presentation = try SVGPresentationController(
            source: SVGPreparedSourceLoader.loadSynchronously(svg),
            autoplay: false
        )
        let host = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 240, height: 100)
        )
        let window = makeFidelityWindow(contentView: host)
        host.mount(.svg(presentation))
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        try await presentation.prepare()
        let webView = try findFidelityWebView(in: presentation.canvasView)
        let probe = WebKitFrameProbe()
        let value = try await probe.callAsyncJavaScript(
            """
            const faces = await document.fonts.load('54px FidelityEmbedded', 'OneView');
            await document.fonts.ready;
            const glyph = document.getElementById('glyph');
            return {
              loaded: faces.length === 1 && faces[0].status === 'loaded',
              loadedFamily: faces[0]?.family || '',
              family: getComputedStyle(glyph).fontFamily,
              width: glyph.getBBox().width
            };
            """,
            in: webView,
            timeout: .seconds(2)
        )
        let payload = try #require(value as? [String: Any])
        #expect(payload["loaded"] as? Bool == true)
        #expect(payload["loadedFamily"] as? String == "FidelityEmbedded")
        #expect((payload["family"] as? String)?.contains("FidelityEmbedded") == true)
        #expect((payload["width"] as? NSNumber)?.doubleValue ?? 0 > 0)
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        _ = try await probe.snapshot(of: webView, configuration: configuration, timeout: .seconds(2))
    }

    private func makeEmbeddedFontFixture() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-svg-font-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let font = URL(fileURLWithPath: "/System/Library/Fonts/SFNS.ttf")
        guard FileManager.default.isReadableFile(atPath: font.path) else {
            throw PresentationPreparationError.unreadable
        }
        try FileManager.default.copyItem(
            at: font,
            to: directory.appendingPathComponent("EmbeddedSystemFont.ttf")
        )
        let svg = directory.appendingPathComponent("font.svg")
        try Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="240" height="100" viewBox="0 0 240 100">
              <style>
                @font-face { font-family: FidelityEmbedded; src: url('EmbeddedSystemFont.ttf') format('truetype'); }
                text { font-family: FidelityEmbedded; font-size: 54px; }
              </style>
              <text id="glyph" x="20" y="70">OneView</text>
            </svg>
            """.utf8
        ).write(to: svg)
        return svg
    }
}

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

@Suite(.enabled(if: ProcessInfo.processInfo.environment["ONEVIEW_FIDELITY_EVIDENCE"] == "1"))
struct PresentationFidelityTextEvidenceTests {
    @Test func multiMegabyteSourceLoadsExactlyUnderTheVisibleLimit() async throws {
        let line = "Every format. One view. Привет. こんにちは。\n"
        let repetitions = (4 * 1024 * 1024 / line.utf8.count) + 1
        let source = String(repeating: line, count: repetitions)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-large-text-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(source.utf8).write(to: url)

        let document = try await TextDocumentLoader.loadDocument(url)

        #expect(document.source == source)
        #expect(document.fileSnapshot.encoding == .utf8(hasBOM: false))
        #expect(document.source.utf8.count >= 4 * 1024 * 1024)
        #expect(document.fileSnapshot.fingerprint == FileContentFingerprint.make(for: url))
    }
}

private func fixtureURL(_ name: String, extension pathExtension: String) throws -> URL {
    try #require(Bundle.module.url(
        forResource: name,
        withExtension: pathExtension,
        subdirectory: "Fixtures"
    ))
}

@MainActor
private func makeFidelityWindow(contentView: NSView) -> NSWindow {
    let window = NSWindow(
        contentRect: contentView.bounds,
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    window.contentView = contentView
    window.backgroundColor = .clear
    window.orderFrontRegardless()
    return window
}

@MainActor
private func findFidelityWebView(in view: NSView) throws -> WKWebView {
    if let webView = view as? WKWebView { return webView }
    for subview in view.subviews {
        if let webView = try? findFidelityWebView(in: subview) { return webView }
    }
    throw PresentationPreparationError.renderingFailed
}

private extension Data {
    mutating func appendLittleEndian(_ value: some FixedWidthInteger) {
        var value = value.littleEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf: $0) }
    }

    mutating func appendTIFFEntry(tag: UInt16, type: UInt16, count: UInt32, value: UInt32) {
        appendLittleEndian(tag)
        appendLittleEndian(type)
        appendLittleEndian(count)
        appendLittleEndian(value)
    }
}
