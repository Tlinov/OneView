import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum TraceCorpusError: Error {
    case imageCreationFailed
    case destinationCreationFailed(URL)
    case destinationWriteFailed(URL)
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
    to: outputDirectory.appendingPathComponent("wide.png"),
    width: 1600,
    height: 500,
    seed: 19
)
try writePNG(
    to: outputDirectory.appendingPathComponent("tall.png"),
    width: 500,
    height: 1600,
    seed: 73
)
try writePNG(
    to: outputDirectory.appendingPathComponent("square.png"),
    width: 900,
    height: 900,
    seed: 131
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
