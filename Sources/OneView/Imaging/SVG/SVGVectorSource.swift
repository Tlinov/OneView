import Foundation

/// A bounded display list collected during the regular metadata pass. It never
/// follows references outside this file. Any unsupported syntax rejects the
/// whole list. Only the original document may then be displayed.
struct SVGVectorSource: Equatable {
    struct Element: Equatable {
        let name: String
        let attributes: [String: String]
        var children: [Element] = []
        var text = ""
    }

    // Estimate retained storage for the display list in addition to the file.
    private(set) var byteCost = 0
    private(set) var definitions: [String: Element] = [:]
    private(set) var shapes: [Element] = []
    private(set) var size = CGSize.zero

    struct Builder {
        private var source = SVGVectorSource()
        private var stack: [Element] = []
        private var ids: Set<String> = []
        private var remainingBytes = 65536
        private var remainingElements = 256

        var result: SVGVectorSource? {
            guard stack.isEmpty, !source.shapes.isEmpty else { return nil }
            return source
        }

        mutating func start(_ name: String, _ attributes: [String: String]) -> Bool {
            guard remainingElements > 0, attributes.count <= 16,
                  let accepted = Self.allowed[name],
                  attributes.keys.allSatisfy({ accepted.contains($0) }) else { return false }
            remainingElements -= 1
            source.byteCost += 256 + attributes.count * 128
            for value in attributes.values {
                source.byteCost += value.utf8.count
                remainingBytes -= value.utf8.count
                if remainingBytes < 0 { return false }
            }
            if let id = attributes["id"], !isIdentifier(id) || !ids.insert(id).inserted { return false }
            guard accepts(name, attributes) else { return false }
            stack.append(Element(name: name, attributes: attributes))
            return true
        }

        private mutating func accepts(_ name: String, _ attributes: [String: String]) -> Bool {
            switch (stack.last?.name, name) {
            case (nil, "svg"):
                guard let size = Self.dimensions(attributes) else { return false }
                source.size = size
            case ("svg", "defs"), ("linearGradient", "stop"), ("filter", "feGaussianBlur"):
                break
            case ("defs", "linearGradient"), ("defs", "filter"):
                guard attributes["id"] != nil else { return false }
            case ("svg", "circle"), ("svg", "ellipse"), ("svg", "rect"), ("svg", "path"), ("svg", "text"):
                break
            default: return false
            }
            return true
        }

        mutating func append(_ text: String) -> Bool {
            guard stack.last?.name == "text" else {
                return text.utf8.allSatisfy { $0 == 32 || $0 == 10 || $0 == 13 || $0 == 9 }
            }
            source.byteCost += text.utf8.count
            remainingBytes -= text.utf8.count
            guard remainingBytes >= 0 else { return false }
            stack[stack.count - 1].text += text
            return true
        }

        mutating func end() {
            guard let element = stack.popLast() else { return }
            switch element.name {
            case "svg", "defs": break
            case "linearGradient", "filter":
                if let id = element.attributes["id"] { source.definitions[id] = element }
            case "stop", "feGaussianBlur":
                stack[stack.count - 1].children.append(element)
            default: source.shapes.append(element)
            }
        }

        private static func dimensions(_ attributes: [String: String]) -> CGSize? {
            guard attributes["xmlns"] == "http://www.w3.org/2000/svg",
                  let pixelWidth = number(attributes["width"]), let pixelHeight = number(attributes["height"]),
                  pixelWidth > 0, pixelHeight > 0 else { return nil }
            if let box = attributes["viewBox"] {
                let parts = box.split(whereSeparator: isSpace)
                guard parts.count == 4, parts.map({ number(String($0)) }) == [0, 0, pixelWidth, pixelHeight]
                else { return nil }
            }
            return CGSize(width: pixelWidth, height: pixelHeight)
        }

        private static let common: Set<String> = ["id", "fill", "opacity", "filter"]
        private static let allowed: [String: Set<String>] = [
            "svg": ["width", "height", "viewBox", "xmlns", "id"],
            "defs": ["id"],
            "linearGradient": ["id", "x1", "y1", "x2", "y2"],
            "stop": ["offset", "stop-color"],
            "filter": ["id", "x", "y", "width", "height"],
            "feGaussianBlur": ["stdDeviation"],
            "rect": common.union(["x", "y", "width", "height", "rx", "ry"]),
            "circle": common.union(["cx", "cy", "r"]),
            "ellipse": common.union(["cx", "cy", "rx", "ry", "stroke", "stroke-width", "transform"]),
            "path": ["id", "d", "fill", "opacity"],
            "text": ["id", "x", "y", "font-family", "font-size", "font-weight", "text-anchor", "fill"],
        ]
    }

    static func isSpace(_ character: Character) -> Bool {
        character == " " || character == "\t" || character == "\n" || character == "\r"
    }

    static func isIdentifier(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.allSatisfy {
            (65 ... 90).contains($0) || (97 ... 122).contains($0)
                || (48 ... 57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func number(_ string: String?, default fallback: CGFloat? = nil) -> CGFloat? {
        guard let string else { return fallback }
        guard !string.isEmpty, string.utf8.count <= 32,
              string.utf8.allSatisfy({ (48 ... 57).contains($0) || $0 == 46 || $0 == 45 || $0 == 43 }),
              !string.hasSuffix("."), let value = Double(string), abs(value) <= 32768 else { return nil }
        return CGFloat(value)
    }

    static func fraction(_ string: String?, default fallback: CGFloat? = nil) -> CGFloat? {
        guard let string else { return fallback }
        if string.hasSuffix("%") {
            guard let value = number(String(string.dropLast())) else { return nil }
            return value / 100
        }
        return number(string)
    }
}
