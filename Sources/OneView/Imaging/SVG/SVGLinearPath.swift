import CoreGraphics
import Foundation

/// A path is usable only if the entire command stream is supported.
/// Keep SVG coordinates at single precision, including relative additions.
struct SVGLinearPath {
    private typealias Point = SIMD2<Float>
    private static let coordinateLimit: Float = 100_000
    private let path = CGMutablePath()
    private var input: ArraySlice<UInt8>
    private var command: Unicode.Scalar = "Z"
    private var relative = false
    private var current = Point.zero
    private var start = Point.zero
    private var cubicControl: Point?
    private var quadraticControl: Point?

    static func make(_ data: String) -> CGPath? {
        guard data.utf8.count <= 64 * 1024 else { return nil }
        var reader = SVGLinearPath(input: Array(data.utf8)[...])
        return reader.parse()
    }

    private mutating func parse() -> CGPath? {
        skipSpaces()
        var segments = 0
        while let byte = input.first {
            guard segments < 4096 else { return nil }
            if (65 ... 90).contains(byte) || (97 ... 122).contains(byte) {
                relative = byte >= 97
                command = Unicode.Scalar(relative ? byte - 32 : byte)
                input.removeFirst()
                skipSpaces()
                guard input.first != UInt8(ascii: ",") else { return nil }
            } else if command == "Z" {
                return nil
            }
            guard segments > 0 || command == "M", appendSegment() else { return nil }
            segments += 1
            skipSpaces()
        }
        return segments == 0 ? nil : path.copy()
    }

    private mutating func appendSegment() -> Bool {
        let origin = relative ? current : .zero
        if command != "S" {
            cubicControl = nil
        }
        if command != "T" {
            quadraticControl = nil
        }
        switch command {
        case "M", "L":
            return moveOrLine(from: origin)
        case "H", "V":
            guard let value = number() else { return false }
            let axis = command == "H" ? 0 : 1
            current[axis] = origin[axis] + value
            guard inRange(current) else { return false }
            path.addLine(to: cgPoint(current))
        case "C", "S":
            return appendCubic(from: origin)
        case "Q", "T":
            return appendQuadratic(from: origin)
        case "Z":
            path.closeSubpath()
            current = start
        default:
            return false
        }
        return true
    }

    private mutating func moveOrLine(from origin: Point) -> Bool {
        guard let end = point(from: origin) else { return false }
        if command == "M" {
            path.move(to: cgPoint(end))
            start = end
            command = "L"
        } else {
            path.addLine(to: cgPoint(end))
        }
        current = end
        return true
    }

    private mutating func appendCubic(from origin: Point) -> Bool {
        let first = command == "C" ? point(from: origin) : reflected(cubicControl)
        guard let first, let second = point(from: origin), let end = point(from: origin) else { return false }
        path.addCurve(to: cgPoint(end), control1: cgPoint(first), control2: cgPoint(second))
        cubicControl = second
        current = end
        return true
    }

    private mutating func appendQuadratic(from origin: Point) -> Bool {
        // Normalize to cubic controls before drawing. Apply relative offsets
        // before division to preserve SVG's single-precision coordinates.
        let rawControl = command == "Q" ? point(from: .zero) : reflected(quadraticControl)
        guard let rawControl, let target = point(from: .zero) else { return false }
        let offset = command == "Q" ? origin : .zero
        let control = rawControl + offset
        let end = target + origin
        guard inRange(control), inRange(end) else { return false }
        let first = (current + 2 * rawControl + 2 * offset) * (Float(1) / 3)
        let second = (target + 2 * rawControl + (command == "Q" ? 3 * origin : origin)) * (Float(1) / 3)
        path.addCurve(to: cgPoint(end), control1: cgPoint(first), control2: cgPoint(second))
        quadraticControl = control
        current = end
        return true
    }

    private func cgPoint(_ point: Point) -> CGPoint {
        CGPoint(x: CGFloat(point.x), y: CGFloat(point.y))
    }

    private func inRange(_ point: Point) -> Bool {
        abs(point.x) <= Self.coordinateLimit && abs(point.y) <= Self.coordinateLimit
    }

    private func reflected(_ previous: Point?) -> Point? {
        guard let previous else { return current }
        let result = 2 * current - previous
        return inRange(result) ? result : nil
    }

    private mutating func point(from origin: Point) -> Point? {
        guard let horizontal = number(), let vertical = number() else { return nil }
        let result = origin + Point(horizontal, vertical)
        return inRange(result) ? result : nil
    }

    private mutating func skipSpaces() {
        while let byte = input.first, byte == 32 || byte == 9 || byte == 10 || byte == 13 {
            input.removeFirst()
        }
    }

    private mutating func consume(_ byte: UInt8) -> Bool {
        guard input.first == byte else { return false }
        input.removeFirst()
        return true
    }

    private mutating func sign() -> Float {
        if consume(UInt8(ascii: "-")) {
            return -1
        }
        _ = consume(UInt8(ascii: "+"))
        return 1
    }

    private mutating func digit() -> Float? {
        guard let byte = input.first, (48 ... 57).contains(byte) else { return nil }
        input.removeFirst()
        return Float(byte - 48)
    }

    private mutating func number() -> Float? {
        skipSpaces()
        if consume(UInt8(ascii: ",")) {
            skipSpaces()
        }
        let polarity = sign()
        let start = input.startIndex
        var value: Float = 0
        while let digit = digit() {
            value = value * 10 + digit
            guard input.startIndex - start <= 7 else { return nil }
        }
        if consume(UInt8(ascii: ".")) {
            let decimalStart = input.startIndex
            var fraction: Float = 0
            var place: Float = 1
            while let digit = digit() {
                guard input.startIndex - decimalStart <= 12 else { return nil }
                place *= 0.1
                fraction += digit * place
            }
            guard input.startIndex > decimalStart else { return nil }
            value += fraction
        } else if start == input.startIndex {
            return nil
        }
        if consume(UInt8(ascii: "e")) || consume(UInt8(ascii: "E")) {
            guard let scale = exponentScale() else { return nil }
            value *= scale
        }
        return value <= Self.coordinateLimit ? value * polarity : nil
    }

    private mutating func exponentScale() -> Float? {
        let direction = sign()
        guard var exponent = digit() else { return nil }
        while let digit = digit() {
            exponent = exponent * 10 + digit
            guard exponent <= 20 else { return nil }
        }
        return Float(pow(10, Double(direction * exponent)))
    }
}
