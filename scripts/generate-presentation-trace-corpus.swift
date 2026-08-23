import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum TraceCorpusError: Error {
    case imageCreationFailed
    case destinationCreationFailed(URL)
    case destinationWriteFailed(URL)
    case pdfCreationFailed(URL)
}

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: generate-presentation-trace-corpus.swift OUTPUT_DIRECTORY\n".utf8))
    exit(64)
}

let outputDirectory = URL(fileURLWithPath: arguments[1], isDirectory: true)
try FileManager.default.createDirectory(
    at: outputDirectory,
    withIntermediateDirectories: true
)

try writePNG(
    to: outputDirectory.appendingPathComponent("01-raster.png"),
    width: 1600,
    height: 500,
    seed: 19
)
try writePDF(
    to: outputDirectory.appendingPathComponent("02-pdf.pdf")
)
try Data(
    """
    <svg xmlns="http://www.w3.org/2000/svg" width="960" height="540" viewBox="0 0 960 540">
      <defs><linearGradient id="g"><stop stop-color="#0A84FF"/><stop offset="1" stop-color="#BF5AF2"/></linearGradient></defs>
      <rect width="960" height="540" fill="url(#g)"/>
      <text x="480" y="285" text-anchor="middle" font-size="64" fill="white">OneView SVG</text>
    </svg>
    """.utf8
).write(to: outputDirectory.appendingPathComponent("03-svg.svg"), options: .atomic)
try Data(
    "# Every format. One view.\n\nThis exact source remains editable text.\n".utf8
).write(to: outputDirectory.appendingPathComponent("05-text.md"), options: .atomic)
let systemPreview = try PropertyListSerialization.data(
    fromPropertyList: ["URL": "https://example.com/oneview-trace"],
    format: .xml,
    options: 0
)
try systemPreview.write(
    to: outputDirectory.appendingPathComponent("06-system-preview.webloc"),
    options: .atomic
)
let idleDirectory = outputDirectory.appendingPathComponent("Idle", isDirectory: true)
try FileManager.default.createDirectory(at: idleDirectory, withIntermediateDirectories: true)
try Data(
    """
    <svg xmlns="http://www.w3.org/2000/svg" width="640" height="360" viewBox="0 0 640 360">
      <rect width="640" height="360" fill="#101820"/>
      <circle cx="160" cy="180" r="72" fill="#35c9c1">
        <animate attributeName="cx" values="160;480;160" dur="1s" repeatCount="indefinite"/>
      </circle>
    </svg>
    """.utf8
).write(to: idleDirectory.appendingPathComponent("paused-animation.svg"), options: .atomic)

func writePNG(to url: URL, width: Int, height: Int, seed: UInt8) throws {
    var pixels = Data(count: width * height * 4)
    pixels.withUnsafeMutableBytes { rawBuffer in
        guard let bytes = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return }
        for row in 0 ..< height {
            for column in 0 ..< width {
                let offset = (row * width + column) * 4
                let horizontal = UInt8((column * 191) / max(width - 1, 1))
                let vertical = UInt8((row * 127) / max(height - 1, 1))
                let checker = UInt8(((column / 48 + row / 48) % 2) * 28)
                bytes[offset] = seed &+ horizontal &+ checker
                bytes[offset + 1] = 255 &- vertical
                bytes[offset + 2] = seed &+ vertical &+ checker
                bytes[offset + 3] = 255
            }
        }
    }
    guard let provider = CGDataProvider(data: pixels as CFData),
          let image = CGImage(
              width: width,
              height: height,
              bitsPerComponent: 8,
              bitsPerPixel: 32,
              bytesPerRow: width * 4,
              space: CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGBitmapInfo(
                  rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              provider: provider,
              decode: nil,
              shouldInterpolate: true,
              intent: .defaultIntent
          )
    else { throw TraceCorpusError.imageCreationFailed }
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else { throw TraceCorpusError.destinationCreationFailed(url) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw TraceCorpusError.destinationWriteFailed(url)
    }
}

func writePDF(to url: URL) throws {
    var mediaBox = CGRect(x: 0, y: 0, width: 720, height: 540)
    guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
        throw TraceCorpusError.pdfCreationFailed(url)
    }
    context.beginPDFPage(nil)
    context.setFillColor(CGColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1))
    context.fill(mediaBox)
    context.setFillColor(CGColor(red: 0.2, green: 0.78, blue: 0.75, alpha: 1))
    context.fill(CGRect(x: 90, y: 150, width: 540, height: 240))
    context.endPDFPage()
    context.closePDF()
}
