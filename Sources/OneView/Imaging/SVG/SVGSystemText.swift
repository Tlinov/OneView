import AppKit
import CoreText

/// A single, unstyled horizontal SVG text run with an explicit system font.
/// Complex scripts, fallback fonts and SVG whitespace folding stay in WebKit.
struct SVGSystemText {
    private enum Anchor {
        case start, middle, end
    }

    private enum Weight {
        case regular, semibold, bold
    }

    private let string: String
    private let size: CGFloat
    private let weight: Weight
    private let anchor: Anchor
    private let origin: CGPoint

    init?(
        string: String, family: String?, size: CGFloat,
        weight: String?, anchor: String?, origin: CGPoint
    ) {
        guard family == "-apple-system",
              (8 ... 256).contains(size), size.rounded() == size,
              Self.validCoordinate(origin.x), Self.validCoordinate(origin.y),
              !string.isEmpty, string.utf8.count <= 256,
              string.utf8.allSatisfy({ (32 ... 126).contains($0) }),
              !string.hasPrefix(" "), !string.hasSuffix(" "), !string.contains("  ")
        else { return nil }

        switch weight {
        case nil, "normal", "400": self.weight = .regular
        case "600":
            // Only short labels have been verified for the variable weight.
            // Longer runs can differ from WebKit at a subpixel boundary.
            guard string.utf8.count <= 24, Self.supportsSemibold else { return nil }
            self.weight = .semibold
        case "bold", "700": self.weight = .bold
        default: return nil
        }

        switch anchor {
        case nil, "start": self.anchor = .start
        case "middle": self.anchor = .middle
        case "end": self.anchor = .end
        default: return nil
        }

        self.string = string
        self.size = size
        self.origin = origin
    }

    /// Restrict positions to exact quarter pixels. Fine fractional font sizes
    /// and positions are sensitive to different rounding during SVG layout.
    private static func validCoordinate(_ value: CGFloat) -> Bool {
        abs(value) <= 65536 && (value * 4).rounded() == value * 4
    }

    // The named system semibold is not necessarily CSS weight 600.
    private static let weightAxis = NSNumber(value: 0x7767_6874) // OpenType 'wght'
    private static let supportsSemibold: Bool = {
        let font = semibold(size: NSFont.systemFontSize)
        let variation = CTFontCopyVariation(font) as? [NSNumber: NSNumber]
        return variation?[weightAxis]?.doubleValue == 600
    }()

    private static func semibold(size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size)
        let descriptor = CTFontDescriptorCreateCopyWithVariation(
            CTFontCopyFontDescriptor(base), weightAxis, 600
        )
        return CTFontCreateWithFontDescriptor(descriptor, size, nil) as NSFont
    }

    /// SVG anchors use individual advances and single-precision fragment endpoints.
    /// The painted run still applies kerning.
    private func startX(font: NSFont, scale: CGFloat) -> CGFloat {
        let start = Float(origin.x * scale)
        if anchor == .start {
            return CGFloat(start)
        }
        let characters = Array(string.utf16)
        var glyphs = Array(repeating: CGGlyph(0), count: characters.count)
        var advances = Array(repeating: CGSize.zero, count: characters.count)
        CTFontGetGlyphsForCharacters(font, characters, &glyphs, glyphs.count)
        CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advances, glyphs.count)
        let length = advances.reduce(Float.zero) { $0 + Float($1.width) }
        let end = start + length
        let width = end - start
        return CGFloat(start - (anchor == .middle ? width / 2 : width))
    }

    /// The caller sets the fill and maps SVG coordinates to pixels, with y down.
    /// Font metrics follow the page scale and backing scale, before magnification.
    func draw(in context: CGContext, scale: CGFloat) {
        let font: NSFont = switch weight {
        case .regular: .systemFont(ofSize: size * scale)
        case .bold: .systemFont(ofSize: size * scale, weight: .bold)
        case .semibold: Self.semibold(size: size * scale)
        }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [
            .font: font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]))
        let oldTextMatrix = context.textMatrix
        context.saveGState()
        context.scaleBy(x: 1 / scale, y: -1 / scale)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: startX(font: font, scale: scale), y: -origin.y * scale)
        CTLineDraw(line, context)
        context.restoreGState()
        context.textMatrix = oldTextMatrix
    }
}
