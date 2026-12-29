import CoreGraphics
import Foundation
import IOSurface

extension SVGVectorSource {
    /// The canvas bounds clip the drawing in points. Only the camera scales it.
    /// The physical raster always includes the full requested display density.
    func render(
        size: CGSize, backing: CGFloat, magnification: CGFloat, budget: PresentationMemoryBudget
    ) async throws -> IOSurface? {
        let pixelWidth = ceil(size.width * backing)
        let pixelHeight = ceil(size.height * backing)
        guard backing == 1 || backing == 2, (0.01 ... 16).contains(magnification),
              (1 ... 8192).contains(pixelWidth), (1 ... 8192).contains(pixelHeight),
              pixelWidth * pixelHeight <= 8_388_608 else { return nil }
        let cost = Self.surfaceCost(width: Int(pixelWidth), height: Int(pixelHeight))
        // At most two additional filter buffers plus conversion and display.
        let temporaryFrames = definitions.values.contains { $0.name == "filter" } ? 4 : 2
        let reserved = cost + temporaryFrames * Int(pixelWidth * pixelHeight) * 4
        return try await budget.withReservation(cost: reserved, priority: .visible) {
            try await rasterize(width: Int(pixelWidth), height: Int(pixelHeight), backing: backing, zoom: magnification)
        }
    }

    @concurrent
    private func rasterize(width: Int, height: Int, backing: CGFloat, zoom: CGFloat) async throws -> IOSurface? {
        try Task.checkCancellation()
        let frame = Frame(width: width, height: height, backing: backing, scale: backing * zoom)
        guard let surface = Self.makeSurface(width: width, height: height),
              surface.lock(options: [], seed: nil) == 0 else { return nil }
        let rendered: Bool
        do {
            rendered = try await paintFrame(frame, into: surface)
        } catch {
            surface.unlock(options: [], seed: nil)
            throw error
        }
        guard surface.unlock(options: [], seed: nil) == 0, rendered else { return nil }
        return surface
    }

    private nonisolated(nonsending) func paintFrame(_ frame: Frame, into surface: IOSurface) async throws -> Bool {
        guard let image = Self.destination(surface) else { return false }
        let background = parallelBackground(in: frame)
        var remaining = Self.workLimit
        var concurrentBudget = remaining
        var foreground = shapes.dropFirst(background.count)
        let filterLimit = frame.width * frame.height / 4
        let concurrentFilter = background.isEmpty ? nil : foreground.first.flatMap { element in
            planBlur(element, scale: frame.scale, pixels: filterLimit, remaining: &concurrentBudget)
        }
        if let blur = concurrentFilter {
            // The first filtered shape reads only its own source. Its two temporary
            // buffers and scratch must fit alongside the background bands.
            // Keep larger filters on the serial path under the same reservation.
            async let filtered = blur.render()
            guard let balance = try await drawBackground(background, in: frame, into: image, budget: concurrentBudget),
                  let rendered = await filtered else { return false }
            try Task.checkCancellation()
            remaining = balance
            prepare(image, in: frame, bottom: frame.height)
            image.saveGState()
            blur.composite(rendered, in: image)
            image.restoreGState()
            foreground = foreground.dropFirst()
        } else {
            if !background.isEmpty {
                guard let balance = try await drawBackground(background, in: frame, into: image) else { return false }
                remaining = balance
            } else {
                image.clear(CGRect(x: 0, y: 0, width: frame.width, height: frame.height))
            }
            prepare(image, in: frame, bottom: frame.height)
        }
        return try draw(foreground, in: image, frame: frame, remaining: &remaining)
    }

    static let workLimit = 32 * 1024 * 1024

    func prepare(_ context: CGContext, in frame: Frame, bottom: Int) {
        context.translateBy(x: 0, y: CGFloat(bottom))
        context.scaleBy(x: frame.scale, y: -frame.scale)
        context.clip(to: CGRect(origin: .zero, size: size))
    }

    func draw(
        _ items: ArraySlice<Element>, in context: CGContext, frame: Frame, remaining: inout Int
    ) throws -> Bool {
        for shape in items {
            try Task.checkCancellation()
            context.saveGState()
            let handled = paint(shape, in: context, scale: frame.scale, backing: frame.backing, remaining: &remaining)
            context.restoreGState()
            if !handled { return false }
        }
        return true
    }

    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    static func bitmap(_ pixelWidth: Int, _ pixelHeight: Int, space: CGColorSpace) -> CGContext? {
        CGContext(
            data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
            bytesPerRow: pixelWidth * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
    }

    private func paint(
        _ shape: Element, in context: CGContext, scale: CGFloat, backing: CGFloat, remaining: inout Int
    ) -> Bool {
        let attributes = shape.attributes
        if shape.name == "text" {
            return Self.text(shape, in: context, scale: scale, backing: backing, remaining: &remaining)
        }
        if attributes["filter"] != nil {
            let pixels = context.width * context.height
            guard let blur = planBlur(shape, scale: scale, pixels: pixels, remaining: &remaining),
                  let image = blur.render() else { return false }
            blur.composite(image, in: context)
            return true
        }
        return paintPath(shape, in: context, scale: scale, remaining: &remaining)
    }

    private func paintPath(
        _ shape: Element, in context: CGContext, scale: CGFloat, remaining: inout Int
    ) -> Bool {
        let attributes = shape.attributes
        guard let opacity = Self.fraction(attributes["opacity"], default: 1),
              (0 ... 1).contains(opacity) else { return false }
        context.setAlpha(opacity)
        guard let path = Self.outline(shape),
              Self.charge(path, scale: scale, remaining: &remaining) else { return false }
        let bounds = path.boundingBoxOfPath
        if let transform = attributes["transform"] {
            guard let rotation = Self.rotation(transform) else { return false }
            context.concatenate(rotation)
        }
        if let stroke = attributes["stroke"] {
            guard opacity == 1, attributes["fill"] == "none",
                  let color = Self.color(stroke),
                  let width = Self.number(attributes["stroke-width"], default: 1), width > 0 else { return false }
            let extra = (bounds.width + bounds.height + width) * width * scale * scale
            guard extra <= CGFloat(remaining) else { return false }
            remaining -= Int(ceil(extra))
            context.setStrokeColor(color)
            context.setLineWidth(width)
            context.addPath(path)
            context.strokePath()
            return true
        }
        // Element opacity applies to the isolated fill. The exact geometric
        // clip matters at fractional extrema of antialiased curves. A filter
        // already produces an isolated image with its own, larger clip.
        let isolate = opacity < 1
        if isolate {
            context.clip(to: bounds)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        defer { if isolate { context.endTransparencyLayer() } }
        return fill(shape, path: path, in: context)
    }

    private static func charge(_ path: CGPath, scale: CGFloat, remaining: inout Int) -> Bool {
        guard !path.isEmpty else { return false }
        let bounds = path.boundingBoxOfPath
        let area = bounds.width * bounds.height * scale * scale
        guard area.isFinite, area > 0, area <= CGFloat(remaining) else { return false }
        remaining -= Int(ceil(area))
        return true
    }

    private func planBlur(_ shape: Element, scale: CGFloat, pixels: Int, remaining: inout Int) -> BlurPlan? {
        let attributes = shape.attributes
        guard let reference = attributes["filter"], attributes["transform"] == nil, attributes["stroke"] == nil,
              let filter = definition(reference, named: "filter"),
              let opacity = Self.fraction(attributes["opacity"], default: 1), (0 ... 1).contains(opacity),
              let color = Self.color(attributes["fill"] ?? "black"), let path = Self.outline(shape),
              Self.charge(path, scale: scale, remaining: &remaining) else { return nil }
        return Self.planBlur(
            filter, shape: (path, color), opacity: opacity, target: (scale, pixels), remaining: &remaining
        )
    }

    private func fill(_ shape: Element, path: CGPath, in context: CGContext) -> Bool {
        let attributes = shape.attributes
        context.addPath(path)
        let fill = attributes["fill"] ?? "black"
        if let color = Self.color(fill) {
            context.setFillColor(color)
            context.fillPath()
            return true
        }
        guard let gradient = definition(fill, named: "linearGradient") else { return false }
        context.clip()
        return Self.gradient(gradient, in: context, bounds: path.boundingBoxOfPath)
    }

    private static func text(
        _ shape: Element, in context: CGContext, scale: CGFloat, backing: CGFloat, remaining: inout Int
    ) -> Bool {
        let attributes = shape.attributes
        guard let size = Self.number(attributes["font-size"]),
              let posX = Self.number(attributes["x"], default: 0), let posY = Self.number(attributes["y"], default: 0),
              let color = Self.color(attributes["fill"] ?? "black"),
              let run = SVGSystemText(
                  string: shape.text, family: attributes["font-family"], size: size, weight: attributes["font-weight"],
                  anchor: attributes["text-anchor"], origin: CGPoint(x: posX, y: posY)
              ) else { return false }
        let glyphArea = size * size * scale * scale * CGFloat(shape.text.utf8.count)
        guard glyphArea <= CGFloat(remaining) else { return false }
        remaining -= Int(ceil(glyphArea))
        context.setFillColor(color)
        run.draw(in: context, scale: backing)
        return true
    }

    private func definition(_ reference: String, named name: String) -> Element? {
        guard reference.hasPrefix("url(#"), reference.last == ")" else { return nil }
        let id = String(reference.dropFirst(5).dropLast())
        guard Self.isIdentifier(id), let element = definitions[id], element.name == name else { return nil }
        return element
    }
}

private extension SVGVectorSource {
    static func outline(_ shape: Element) -> CGPath? {
        let attributes = shape.attributes
        switch shape.name {
        case "rect":
            guard let posX = number(attributes["x"], default: 0), let posY = number(attributes["y"], default: 0),
                  let pixelWidth = number(attributes["width"]), let pixelHeight = number(attributes["height"]),
                  pixelWidth > 0, pixelHeight > 0,
                  let radiusX = number(attributes["rx"] ?? attributes["ry"], default: 0), radiusX >= 0,
                  let radiusY = number(attributes["ry"] ?? attributes["rx"], default: 0), radiusY >= 0
            else { return nil }
            let frame = CGRect(x: posX, y: posY, width: pixelWidth, height: pixelHeight)
            if radiusX == 0 || radiusY == 0 { return CGPath(rect: frame, transform: nil) }
            return CGPath(
                roundedRect: frame, cornerWidth: min(pixelWidth / 2, radiusX),
                cornerHeight: min(pixelHeight / 2, radiusY), transform: nil
            )
        case "circle", "ellipse":
            guard let posX = number(attributes["cx"], default: 0), let posY = number(attributes["cy"], default: 0),
                  let radiusX = number(attributes["rx"] ?? attributes["r"]), radiusX > 0,
                  let radiusY = number(attributes["ry"] ?? attributes["r"]), radiusY > 0
            else { return nil }
            let frame = CGRect(x: posX - radiusX, y: posY - radiusY, width: 2 * radiusX, height: 2 * radiusY)
            return CGPath(ellipseIn: frame, transform: nil)
        case "path":
            guard let data = attributes["d"] else { return nil }
            return SVGLinearPath.make(data)
        default: return nil
        }
    }

    static func rotation(_ value: String) -> CGAffineTransform? {
        guard value.hasPrefix("rotate("), value.last == ")" else { return nil }
        let components = value.dropFirst(7).dropLast().split(whereSeparator: isSpace)
        guard components.count == 3, let degrees = number(String(components[0])),
              let posX = number(String(components[1])), let posY = number(String(components[2])) else { return nil }
        return CGAffineTransform(translationX: posX, y: posY)
            .rotated(by: degrees * .pi / 180).translatedBy(x: -posX, y: -posY)
    }

    static func color(_ string: String) -> CGColor? {
        let rgb: UInt32
        switch string {
        case "black": rgb = 0
        case "white": rgb = 0xFFFFFF
        case "red": rgb = 0xFF0000
        case "green": rgb = 0x008000
        case "blue": rgb = 0x0000FF
        default:
            guard string.hasPrefix("#"), string.utf8.count == 7 || string.utf8.count == 4,
                  string.dropFirst().allSatisfy(\.isHexDigit), let hex = UInt32(string.dropFirst(), radix: 16)
            else { return nil }
            rgb = string.utf8.count == 7 ? hex : ((hex & 0xF00) << 8 | (hex & 0xF0) << 4 | (hex & 0xF)) * 17
        }
        return CGColor(colorSpace: sRGB, components: [
            CGFloat(rgb >> 16) / 255, CGFloat((rgb >> 8) & 255) / 255, CGFloat(rgb & 255) / 255, 1,
        ])
    }

    static func gradient(_ gradient: Element, in context: CGContext, bounds: CGRect) -> Bool {
        let attributes = gradient.attributes
        guard let startX = fraction(attributes["x1"], default: 0), let startY = fraction(attributes["y1"], default: 0),
              let endX = fraction(attributes["x2"], default: 1), let endY = fraction(attributes["y2"], default: 0),
              startX != endX || startY != endY, gradient.children.count >= 2 else { return false }
        var colors: [CGColor] = []
        var locations: [CGFloat] = []
        for stop in gradient.children {
            guard let color = color(stop.attributes["stop-color"] ?? "black"),
                  let offset = fraction(stop.attributes["offset"], default: 0),
                  (0 ... 1).contains(offset), locations.last.map({ $0 < offset }) ?? true else { return false }
            colors.append(color)
            locations.append(offset)
        }
        guard let fill = CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: locations)
        else { return false }
        context.translateBy(x: bounds.minX, y: bounds.minY)
        context.scaleBy(x: bounds.width, y: bounds.height)
        context.drawLinearGradient(
            fill, start: CGPoint(x: startX, y: startY), end: CGPoint(x: endX, y: endY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        return true
    }
}
