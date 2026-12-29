import Foundation

/// Share one allowlist for self-contained drawings. Text needs document rendering
/// and is therefore allowed only when considering reuse of a document view.
struct SVGDrawingEligibility {
    private static let turbulenceName = Data("feTurbulence".utf8)
    private static let documentType = Data("<!DOCTYPE".utf8)
    private let checksViewReuse: Bool
    private var isSelfContained = true
    private var hasTurbulence = false
    private var sawRoot = false

    init?(data: Data, allowsDirectData: Bool) {
        // Keep the existing image-mode path for turbulence and let XMLParser
        // identify its elements directly in UTF-16 and UTF-32 encodings.
        if data.prefix(4).contains(0) || data.range(of: Self.turbulenceName) != nil {
            checksViewReuse = false
            return
        }
        // A direct UTF-8 navigation must not reinterpret a declared encoding.
        // Keep larger documents on the streaming path and exclude DTD defaults.
        guard data.count <= 256 * 1024, allowsDirectData else { return nil }
        checksViewReuse = true
    }

    var usesOpeningImage: Bool {
        !checksViewReuse && isSelfContained && hasTurbulence
    }

    var canReuseWebView: Bool {
        checksViewReuse && isSelfContained && sawRoot && !hasTurbulence
    }

    static func allowsDirectData(_ data: Data) -> Bool {
        !data.prefix(4).contains(0) && usesUTF8(data) && data.range(of: documentType) == nil
    }

    private static func usesUTF8(_ data: Data) -> Bool {
        let bytes = data.dropFirst(data.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0)
        // With no encoding declaration XMLParser validates UTF-8 by default.
        guard bytes.starts(with: "<?xml".utf8) else { return true }
        let declaration = bytes.prefix(256).prefix { $0 != 62 }
        guard declaration.count < 256, let text = String(bytes: declaration, encoding: .utf8) else { return false }
        let header = text.lowercased().filter { !$0.isWhitespace }
        return !header.contains("encoding")
            || header.contains("encoding=\"utf-8\"") || header.contains("encoding='utf-8'")
    }

    private mutating func disqualify() {
        isSelfContained = false
    }

    mutating func inspect(name: String, localName: String, attributes: [String: String]) {
        guard isSelfContained else { return }
        let isText = checksViewReuse && (localName == "text" || localName == "tspan")
        guard isText || Self.drawingElements.contains(localName) else { return disqualify() }
        if checksViewReuse {
            guard !name.contains(":"), sawRoot || attributes["xmlns"] != nil else { return disqualify() }
        }
        if !sawRoot {
            sawRoot = true
            if !Self.rootEffects.isDisjoint(with: attributes.keys) { return disqualify() }
        }
        if localName == "feturbulence" { hasTurbulence = true }
        isSelfContained = attributes.allSatisfy { isDrawingAttribute($0.key, value: $0.value) }
    }

    private func isDrawingAttribute(_ name: String, value: String) -> Bool {
        switch name {
        case "xmlns":
            !checksViewReuse || value == "http://www.w3.org/2000/svg"
        case "xmlns:xlink":
            !checksViewReuse || value == "http://www.w3.org/1999/xlink"
        case "font-family", "font-size", "font-weight", "font-style", "text-anchor":
            checksViewReuse
        case "href", "xlink:href":
            value.hasPrefix("#")
        case "style":
            Self.isSimpleBlend(value)
        case "fill", "stroke", "filter", "mask", "clip-path", "cursor",
             "marker", "marker-start", "marker-mid", "marker-end":
            Self.isLocalPaint(value)
        default:
            Self.drawingAttributes.contains(name)
        }
    }

    private static let rootEffects: Set<String> = ["filter", "mask", "clip-path", "opacity", "style", "transform"]

    private static func isSimpleBlend(_ style: String) -> Bool {
        let words = style.lowercased().split { $0 == ":" || $0 == ";" || $0.isWhitespace }
        guard words.count == 2, words[0] == "mix-blend-mode" else { return false }
        return blendModes.contains(String(words[1]))
    }

    private static let blendModes: Set<String> = [
        "normal", "multiply", "screen", "overlay", "darken", "lighten", "color-dodge", "color-burn",
        "hard-light", "soft-light", "difference", "exclusion", "hue", "saturation", "color", "luminosity",
    ]

    private static func isLocalPaint(_ value: String) -> Bool {
        // The common paint-server reference is deliberately a cheap ASCII scan.
        if value.hasPrefix("url(#"), value.last == ")" {
            return value.utf8.dropFirst(5).dropLast().allSatisfy { byte in
                (65 ... 90).contains(byte) || (97 ... 122).contains(byte)
                    || (48 ... 57).contains(byte) || [45, 46, 95].contains(byte)
            }
        }
        if value.contains("\\") || value.contains("/") || value.contains("@") { return false }
        let css = value.lowercased()
        return !css.contains("url") && !css.contains("var(") && !css.contains("env(")
    }

    /// Unknown attributes can depend on sibling documents, CSS or system settings.
    private static let drawingAttributes: Set<String> = [
        "id", "class", "role", "aria-label", "aria-labelledby", "xml:space",
        "width", "height", "viewBox", "preserveAspectRatio", "version", "x", "y", "x1", "x2", "y1", "y2",
        "cx", "cy", "fx", "fy", "fr", "r", "rx", "ry", "d", "points", "pathLength", "transform",
        "opacity", "fill-opacity", "fill-rule", "stroke-opacity", "stroke-width", "stroke-linecap",
        "stroke-linejoin", "stroke-miterlimit", "stroke-dasharray", "stroke-dashoffset", "clip-rule",
        "clipPathUnits", "color", "color-interpolation", "color-interpolation-filters", "shape-rendering",
        "gradientUnits", "gradientTransform", "spreadMethod", "offset", "stop-color", "stop-opacity",
        "filterUnits", "primitiveUnits", "maskUnits", "maskContentUnits", "patternUnits", "patternContentUnits",
        "patternTransform", "in", "in2", "result", "stdDeviation", "dx", "dy", "mode", "operator",
        "k1", "k2", "k3", "k4", "scale", "xChannelSelector", "yChannelSelector", "values", "type",
        "tableValues", "slope", "intercept", "amplitude", "exponent", "baseFrequency", "numOctaves",
        "seed", "stitchTiles", "flood-color", "flood-opacity",
    ]

    private static let drawingElements: Set<String> = [
        "svg", "title", "desc", "defs", "g", "path", "circle", "ellipse", "line", "rect", "polygon", "polyline",
        "lineargradient", "radialgradient", "stop", "clippath", "mask", "filter", "pattern", "use", "symbol",
        "feblend", "fecolormatrix", "fecomponenttransfer", "fecomposite", "fedisplacementmap", "feflood",
        "fefunca", "fefuncb", "fefuncg", "fefuncr", "fegaussianblur", "femerge", "femergenode", "feoffset",
        "fetile", "feturbulence",
    ]
}
