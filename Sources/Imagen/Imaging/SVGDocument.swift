import CoreGraphics
import Foundation

enum SVGSourceSniffer {
    static func recognizes(_ url: URL, maximumCount: Int = 4096) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try recognizes(handle.read(upToCount: maximumCount) ?? Data())
    }

    static func recognizes(_ data: Data) -> Bool {
        let delegate = SVGRootSniffer()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        _ = parser.parse()
        return delegate.isSVG
    }
}

struct SVGDocument: Equatable {
    let url: URL
    let sourceData: Data
    let sourceGeometry: ImageSourceGeometry

    init(
        url: URL,
        sourceData: Data,
        sourceGeometry: ImageSourceGeometry
    ) {
        self.url = url.standardizedFileURL
        self.sourceData = sourceData
        self.sourceGeometry = sourceGeometry
    }

    func moved(to url: URL) -> SVGDocument {
        SVGDocument(
            url: url,
            sourceData: sourceData,
            sourceGeometry: sourceGeometry
        )
    }
}

private final class SVGRootSniffer: NSObject, XMLParserDelegate {
    private(set) var isSVG = false

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI _: String?,
        qualifiedName _: String?,
        attributes _: [String: String] = [:]
    ) {
        isSVG = elementName.split(separator: ":").last?.lowercased() == "svg"
        parser.abortParsing()
    }
}

enum SVGDocumentLoader {
    static func load(
        _ url: URL,
        priority: TaskPriority = Task.currentPriority
    ) async throws -> SVGDocument {
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "PrepareSource",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("PrepareSource", interval) }

        return try await Task.detached(priority: priority) {
            try loadSynchronously(url)
        }.value
    }

    static func loadSynchronously(_ url: URL) throws -> SVGDocument {
        let url = url.standardizedFileURL
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw PresentationPreparationError.unreadable
        }

        let metadata = SVGMetadataParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = metadata
        guard parser.parse(), metadata.isSVG else {
            throw PresentationPreparationError.unreadable
        }

        return SVGDocument(
            url: url,
            sourceData: data,
            sourceGeometry: .points(metadata.intrinsicSize)
        )
    }
}

private final class SVGMetadataParser: NSObject, XMLParserDelegate {
    private var rootAttributes: [String: String]?
    private(set) var isSVG = false

    var intrinsicSize: CGSize {
        let attributes = rootAttributes ?? [:]
        let viewBox = SVGViewBox(attributes["viewBox"] ?? attributes["viewbox"])
        let width = SVGLength(attributes["width"])
        let height = SVGLength(attributes["height"])

        switch (width?.points, height?.points, viewBox?.size) {
        case let (width?, height?, _):
            return CGSize(width: width, height: height)
        case let (width?, nil, viewBox?):
            return CGSize(width: width, height: width * viewBox.height / viewBox.width)
        case let (nil, height?, viewBox?):
            return CGSize(width: height * viewBox.width / viewBox.height, height: height)
        case let (_, _, viewBox?):
            return viewBox
        case let (width?, nil, nil):
            return CGSize(width: width, height: 150)
        case let (nil, height?, nil):
            return CGSize(width: 300, height: height)
        case (nil, nil, nil):
            return CGSize(width: 300, height: 150)
        }
    }

    func parser(
        _: XMLParser,
        didStartElement elementName: String,
        namespaceURI _: String?,
        qualifiedName _: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let localName = elementName.split(separator: ":").last?.lowercased() ?? ""
        if rootAttributes == nil {
            isSVG = localName == "svg"
            rootAttributes = attributeDict
        }
    }
}

private struct SVGViewBox {
    let size: CGSize

    init?(_ source: String?) {
        guard let source else { return nil }
        let values = source
            .split { $0.isWhitespace || $0 == "," }
            .compactMap { Double($0) }
        guard values.count == 4,
              values[2].isFinite, values[3].isFinite,
              values[2] > 0, values[3] > 0
        else { return nil }
        size = CGSize(width: values[2], height: values[3])
    }
}

private struct SVGLength {
    let points: CGFloat

    init?(_ source: String?) {
        guard let source else { return nil }
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let scanner = Scanner(string: trimmedSource)
        scanner.locale = Locale(identifier: "en_US_POSIX")
        guard let value = scanner.scanDouble(), value.isFinite, value > 0 else { return nil }
        let unit = String(trimmedSource[scanner.currentIndex...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let scale = Self.pointsPerUnit(unit) else { return nil }
        let resolved = value * scale
        guard resolved.isFinite, resolved > 0 else { return nil }
        points = CGFloat(resolved)
    }

    private static func pointsPerUnit(_ unit: String) -> Double? {
        switch unit {
        case "", "px": 1
        case "pt": 96 / 72
        case "pc": 16
        case "in": 96
        case "cm": 96 / 2.54
        case "mm": 96 / 25.4
        case "q": 96 / 101.6
        default: nil
        }
    }
}
