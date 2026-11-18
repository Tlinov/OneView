import Foundation

/// An SVG rendered as an image has no script, interaction, or external resources.
/// Only self-contained drawing elements with costly turbulence can use that mode.
struct SVGOpeningImageEligibility {
    private var isSelfContained = true
    private var hasTurbulence = false
    private var sawRoot = false

    var isEligible: Bool {
        isSelfContained && hasTurbulence
    }

    mutating func disqualify() {
        isSelfContained = false
    }

    mutating func inspect(element: String, attributes: [String: String]) {
        guard isSelfContained else { return }
        guard Self.drawingElements.contains(element) else { return disqualify() }
        if !sawRoot {
            sawRoot = true
            if !Self.rootEffects.isDisjoint(with: attributes.keys) { return disqualify() }
        }
        if element == "feturbulence" { hasTurbulence = true }
        isSelfContained = attributes.allSatisfy { Self.isDrawingAttribute($0.key, value: $0.value) }
    }

    private static func isDrawingAttribute(_ name: String, value: String) -> Bool {
        switch name {
        case "href", "xlink:href":
            value.hasPrefix("#")
        case "style":
            isSimpleBlend(value)
        case "fill", "stroke", "filter", "mask", "clip-path", "cursor",
             "marker", "marker-start", "marker-mid", "marker-end":
            isLocalPaint(value)
        default:
            drawingAttributes.contains(name)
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
        "xmlns", "xmlns:xlink", "id", "class", "role", "aria-label", "aria-labelledby", "xml:space",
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
