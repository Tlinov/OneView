#!/usr/bin/env swift

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
let source = root.appendingPathComponent("Resources/AppIcon.svg")
let output = root.appendingPathComponent("Resources/AppIcon.icns")
let workspace = FileManager.default.temporaryDirectory
    .appendingPathComponent("OneView-AppIcon-\(UUID().uuidString)", isDirectory: true)
let iconset = workspace.appendingPathComponent("AppIcon.iconset", isDirectory: true)
let stagedOutput = workspace.appendingPathComponent("AppIcon.icns")

guard let sourceImage = NSImage(contentsOf: source),
      sourceImage.size.width > 0,
      sourceImage.size.height > 0
else {
    throw AppIconError.unreadableSource(source.path)
}

try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: workspace) }

let variants: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for variant in variants {
    try render(
        sourceImage,
        pixels: variant.pixels,
        to: iconset.appendingPathComponent(variant.name)
    )
}

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconset.path, "-o", stagedOutput.path]
try process.run()
process.waitUntilExit()
guard process.terminationStatus == 0 else {
    throw AppIconError.iconutil(process.terminationStatus)
}

try Data(contentsOf: stagedOutput).write(to: output, options: .atomic)

print(output.path)

func render(_ sourceImage: NSImage, pixels: Int, to destination: URL) throws {
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let bitmapContext = CGContext(
              data: nil,
              width: pixels,
              height: pixels,
              bitsPerComponent: 8,
              bytesPerRow: 0,
              space: colorSpace,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          )
    else {
        throw AppIconError.bitmapContext(pixels)
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmapContext, flipped: false)
    NSGraphicsContext.current?.imageInterpolation = NSImageInterpolation.high
    NSGraphicsContext.current?.shouldAntialias = true
    bitmapContext.clear(CGRect(x: 0, y: 0, width: pixels, height: pixels))
    sourceImage.draw(
        in: NSRect(x: 0, y: 0, width: pixels, height: pixels),
        from: .zero,
        operation: .sourceOver,
        fraction: 1,
        respectFlipped: false,
        hints: [.interpolation: NSImageInterpolation.high]
    )
    bitmapContext.flush()
    NSGraphicsContext.restoreGraphicsState()

    guard let image = bitmapContext.makeImage(),
          let imageDestination = CGImageDestinationCreateWithURL(
              destination as CFURL,
              UTType.png.identifier as CFString,
              1,
              nil
          )
    else {
        throw AppIconError.pngEncoding(pixels)
    }
    CGImageDestinationAddImage(imageDestination, image, nil)
    guard CGImageDestinationFinalize(imageDestination) else {
        throw AppIconError.pngEncoding(pixels)
    }
}

enum AppIconError: Error, CustomStringConvertible {
    case unreadableSource(String)
    case bitmapContext(Int)
    case pngEncoding(Int)
    case iconutil(Int32)

    var description: String {
        switch self {
        case let .unreadableSource(path):
            "App icon SVG is unreadable: \(path)"
        case let .bitmapContext(pixels):
            "Could not create the \(pixels)x\(pixels) app icon canvas"
        case let .pngEncoding(pixels):
            "Could not encode the \(pixels)x\(pixels) app icon"
        case let .iconutil(status):
            "iconutil failed with status \(status)"
        }
    }
}
