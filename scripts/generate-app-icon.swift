#!/usr/bin/env swift

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
let iconset = root.appendingPathComponent("Resources/AppIcon.iconset", isDirectory: true)
let output = root.appendingPathComponent("Resources/AppIcon.icns")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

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
    try drawIcon(pixels: variant.pixels, to: iconset.appendingPathComponent(variant.name))
}

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try process.run()
process.waitUntilExit()
guard process.terminationStatus == 0 else { exit(process.terminationStatus) }
try FileManager.default.removeItem(at: iconset)
print(output.path)

func drawIcon(pixels: Int, to url: URL) throws {
    let size = CGFloat(pixels)
    let colorSpace = CGColorSpace(name: CGColorSpace.displayP3)!
    guard let context = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { throw IconError.context }

    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)

    let tile = CGRect(x: size * 0.035, y: size * 0.035, width: size * 0.93, height: size * 0.93)
    let tilePath = CGPath(
        roundedRect: tile,
        cornerWidth: size * 0.215,
        cornerHeight: size * 0.215,
        transform: nil
    )
    context.saveGState()
    context.addPath(tilePath)
    context.clip()
    let background = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 0.16, green: 0.17, blue: 0.20, alpha: 1),
            CGColor(red: 0.035, green: 0.037, blue: 0.046, alpha: 1),
        ] as CFArray,
        locations: [0, 1]
    )!
    context.drawLinearGradient(
        background,
        start: CGPoint(x: size * 0.25, y: size * 0.95),
        end: CGPoint(x: size * 0.78, y: size * 0.05),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    let glow = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 0.46, green: 0.53, blue: 0.73, alpha: 0.22),
            CGColor(red: 0.46, green: 0.53, blue: 0.73, alpha: 0),
        ] as CFArray,
        locations: [0, 1]
    )!
    context.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: size * 0.35, y: size * 0.76),
        startRadius: 0,
        endCenter: CGPoint(x: size * 0.35, y: size * 0.76),
        endRadius: size * 0.7,
        options: []
    )
    context.restoreGState()

    context.setStrokeColor(CGColor(gray: 1, alpha: 0.11))
    context.setLineWidth(size * 0.012)
    context.addPath(tilePath)
    context.strokePath()

    let frame = CGRect(x: size * 0.23, y: size * 0.21, width: size * 0.54, height: size * 0.59)
    let framePath = CGPath(
        roundedRect: frame,
        cornerWidth: size * 0.092,
        cornerHeight: size * 0.092,
        transform: nil
    )
    context.setShadow(offset: CGSize(width: 0, height: -size * 0.018), blur: size * 0.06, color: CGColor(gray: 0, alpha: 0.5))
    context.setStrokeColor(CGColor(red: 0.94, green: 0.95, blue: 0.98, alpha: 0.95))
    context.setLineWidth(size * 0.052)
    context.setLineJoin(.round)
    context.addPath(framePath)
    context.strokePath()
    context.setShadow(offset: .zero, blur: 0)

    context.setFillColor(CGColor(red: 0.94, green: 0.76, blue: 0.51, alpha: 0.95))
    context.fillEllipse(in: CGRect(x: size * 0.57, y: size * 0.60, width: size * 0.092, height: size * 0.092))

    context.beginPath()
    context.move(to: CGPoint(x: size * 0.295, y: size * 0.34))
    context.addLine(to: CGPoint(x: size * 0.435, y: size * 0.50))
    context.addLine(to: CGPoint(x: size * 0.535, y: size * 0.405))
    context.addLine(to: CGPoint(x: size * 0.675, y: size * 0.55))
    context.addLine(to: CGPoint(x: size * 0.72, y: size * 0.50))
    context.setStrokeColor(CGColor(red: 0.94, green: 0.95, blue: 0.98, alpha: 0.95))
    context.setLineWidth(size * 0.045)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.strokePath()

    guard let image = context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(
              url as CFURL,
              UTType.png.identifier as CFString,
              1,
              nil
          )
    else { throw IconError.destination }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw IconError.destination }
}

enum IconError: Error {
    case context
    case destination
}
