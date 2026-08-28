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
guard CommandLine.arguments.count == 2 else {
    throw AppIconError.usage
}

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let workspace = FileManager.default.temporaryDirectory
    .appendingPathComponent("OneView-AppIcon-\(UUID().uuidString)", isDirectory: true)
let stagedOutput = workspace.appendingPathComponent("AppIcon.icns")

guard let sourceImage = NSImage(contentsOf: source),
      sourceImage.size.width > 0,
      sourceImage.size.height > 0
else {
    throw AppIconError.unreadableSource(source.path)
}

try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: workspace) }

let variants: [(points: Int, scale: Int)] = [
    (16, 1),
    (16, 2),
    (32, 1),
    (32, 2),
    (128, 1),
    (128, 2),
    (256, 1),
    (256, 2),
    (512, 1),
    (512, 2),
]

guard let destination = CGImageDestinationCreateWithURL(
    stagedOutput as CFURL,
    UTType.icns.identifier as CFString,
    variants.count,
    nil
) else {
    throw AppIconError.icnsDestination
}

for variant in variants {
    let image = try render(sourceImage, pixels: variant.points * variant.scale)
    CGImageDestinationAddImage(
        destination,
        image,
        [
            kCGImagePropertyDPIWidth: 72 * variant.scale,
            kCGImagePropertyDPIHeight: 72 * variant.scale,
        ] as CFDictionary
    )
}

guard CGImageDestinationFinalize(destination) else {
    throw AppIconError.icnsEncoding
}

try Data(contentsOf: stagedOutput).write(to: output, options: .atomic)

print(output.path)

func render(_ sourceImage: NSImage, pixels: Int) throws -> CGImage {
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

    guard let image = bitmapContext.makeImage() else {
        throw AppIconError.bitmapImage(pixels)
    }
    return image
}

enum AppIconError: Error, CustomStringConvertible {
    case usage
    case unreadableSource(String)
    case bitmapContext(Int)
    case bitmapImage(Int)
    case icnsDestination
    case icnsEncoding

    var description: String {
        switch self {
        case .usage:
            "Usage: generate-app-icon.swift OUTPUT.icns"
        case let .unreadableSource(path):
            "App icon SVG is unreadable: \(path)"
        case let .bitmapContext(pixels):
            "Could not create the \(pixels)x\(pixels) app icon canvas"
        case let .bitmapImage(pixels):
            "Could not render the \(pixels)x\(pixels) app icon"
        case .icnsDestination:
            "Could not create the ICNS app icon destination"
        case .icnsEncoding:
            "Could not encode the ICNS app icon"
        }
    }
}
