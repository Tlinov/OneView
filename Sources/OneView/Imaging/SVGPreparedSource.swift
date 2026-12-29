import CoreGraphics
import CryptoKit
import Foundation

enum SVGSourceSniffer {
    static func recognizes(
        _ url: URL,
        maximumCount: Int = PresentationSourceAdmissionPolicy.standard.maximumSVGBytes
    ) throws -> Bool {
        try Task.checkCancellation()
        guard let input = SVGRootInputStream(url, limit: maximumCount) else { return false }
        let result = rootIsSVG(XMLParser(stream: input))
        try Task.checkCancellation()
        return result == true
    }

    static func recognizes(_ data: Data, truncated: Bool, at url: URL) throws -> Bool {
        if let result = rootIsSVG(XMLParser(data: data)) { return result }
        guard truncated, url.pathExtension.lowercased() == "svg" else { return false }
        // The small prefix may stop in the middle of a legal XML prologue.
        // Parse just to the first element, never assuming SVG from the suffix.
        return try recognizes(url)
    }

    private static func rootIsSVG(_ parser: XMLParser) -> Bool? {
        let delegate = SVGRootSniffer()
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        _ = parser.parse()
        return delegate.isSVG
    }
}

private final class SVGRootInputStream: InputStream {
    private let input: InputStream
    private var remaining: Int
    private let deadline = ContinuousClock.now.advanced(by: .milliseconds(250))

    init?(_ url: URL, limit: Int) {
        guard let input = InputStream(url: url) else { return nil }
        self.input = input
        remaining = limit
        super.init(data: Data())
    }

    override func open() {
        input.open()
    }

    override func close() {
        input.close()
    }

    override var streamStatus: Stream.Status {
        input.streamStatus
    }

    override var streamError: Error? {
        input.streamError
    }

    override var hasBytesAvailable: Bool {
        remaining > 0 && input.hasBytesAvailable
    }

    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
        guard remaining > 0, !Task.isCancelled, ContinuousClock.now < deadline else { return 0 }
        let count = input.read(buffer, maxLength: min(len, remaining, 16384))
        if count > 0 { remaining -= count }
        return count
    }
}

package struct SVGPreparedSource: Equatable {
    let sourceURL: URL
    let resourceRoot: EmbeddedDocumentResourceRoot?
    let sourceData: Data
    let sourceFingerprint: String
    let contentHash: String
    package let sourceGeometry: ImageSourceGeometry
    let hasAuthoredScript: Bool
    let hasDeclarativeAnimation: Bool
    let hasAuthoredInteraction: Bool
    let usesOpeningImage: Bool
    let canReuseWebView: Bool
    let vector: SVGVectorSource?

    init(
        sourceURL: URL,
        sourceData: Data,
        sourceFingerprint: String,
        sourceGeometry: ImageSourceGeometry,
        hasAuthoredScript: Bool,
        hasDeclarativeAnimation: Bool,
        hasAuthoredInteraction: Bool,
        usesOpeningImage: Bool,
        canReuseWebView: Bool = false,
        vector: SVGVectorSource? = nil
    ) {
        self.sourceURL = sourceURL.standardizedFileURL
        resourceRoot = try? EmbeddedDocumentResourceRoot(self.sourceURL.deletingLastPathComponent())
        self.sourceData = sourceData
        self.sourceFingerprint = sourceFingerprint
        contentHash = SHA256.hash(data: sourceData)
            .map { String(format: "%02x", $0) }
            .joined()
        self.sourceGeometry = sourceGeometry
        self.hasAuthoredScript = hasAuthoredScript
        self.hasDeclarativeAnimation = hasDeclarativeAnimation
        self.hasAuthoredInteraction = hasAuthoredInteraction
        self.usesOpeningImage = usesOpeningImage
        self.canReuseWebView = canReuseWebView
        self.vector = vector
    }
}

private final class SVGRootSniffer: NSObject, XMLParserDelegate {
    private(set) var isSVG: Bool?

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

enum SVGPreparedSourceLoader {
    static func load(
        _ url: URL,
        priority: TaskPriority = Task.currentPriority,
        admissionPolicy: PresentationSourceAdmissionPolicy = .standard,
        memoryBudget: PresentationMemoryBudget = .shared,
        workPriority: PresentationMemoryBudget.WorkPriority? = nil,
        readSource: @escaping StableSourcePreparation.SourceReader = StableSourcePreparation.readSource
    ) async throws -> SVGPreparedSource {
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "PrepareSource",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("PrepareSource", interval) }

        return try await StableSourcePreparation.prepare(
            .init(
                url: url,
                family: .svg,
                admissionPolicy: admissionPolicy,
                memoryBudget: memoryBudget,
                priority: priority,
                workPriority: workPriority
            ),
            readSource: readSource
        ) { snapshot in
            try preparedSource(url, snapshot: snapshot)
        }
    }

    static func loadSynchronously(
        _ url: URL,
        admissionPolicy: PresentationSourceAdmissionPolicy = .standard
    ) throws -> SVGPreparedSource {
        let url = url.standardizedFileURL
        for _ in 0 ..< 2 {
            let admission = try admissionPolicy.admit(url, family: .svg)
            switch try StableFileContentReader.readAttempt(
                url,
                expectedBytes: admission.fileBytes,
                maximumBytes: admissionPolicy.maximumSVGBytes
            ) {
            case let .snapshot(snapshot):
                return try preparedSource(url, snapshot: snapshot)
            case .changed:
                continue
            }
        }
        throw PresentationPreparationError.sourceChangedDuringPreparation
    }

    private static func preparedSource(
        _ url: URL,
        snapshot: StableFileContentSnapshot
    ) throws -> SVGPreparedSource {
        let data = snapshot.data

        let metadata = SVGMetadataParser(data: data)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = metadata
        guard parser.parse(), metadata.isSVG else {
            throw PresentationPreparationError.unreadable
        }

        let size = metadata.intrinsicSize
        let isStatic = !metadata.hasAuthoredInteraction && !metadata.hasAuthoredScript
            && !metadata.hasDeclarativeAnimation
        return SVGPreparedSource(
            sourceURL: url,
            sourceData: data,
            sourceFingerprint: snapshot.fingerprint,
            sourceGeometry: .points(size),
            hasAuthoredScript: metadata.hasAuthoredScript,
            hasDeclarativeAnimation: metadata.hasDeclarativeAnimation,
            hasAuthoredInteraction: metadata.hasAuthoredInteraction,
            usesOpeningImage: isStatic && size.width * size.height >= 512 * 512
                && metadata.drawing?.usesOpeningImage == true,
            canReuseWebView: isStatic && metadata.drawing?.canReuseWebView == true,
            vector: isStatic ? metadata.vector?.result : nil
        )
    }
}

private final class SVGMetadataParser: NSObject, XMLParserDelegate {
    private(set) var drawing: SVGDrawingEligibility?
    private(set) var vector: SVGVectorSource.Builder?

    init(data: Data) {
        let direct = SVGDrawingEligibility.allowsDirectData(data)
        drawing = SVGDrawingEligibility(data: data, allowsDirectData: direct)
        vector = direct ? SVGVectorSource.Builder() : nil
    }

    private var rootAttributes: [String: String]?
    private(set) var isSVG = false
    private(set) var hasAuthoredScript = false
    private(set) var hasDeclarativeAnimation = false
    private(set) var hasAuthoredInteraction = false

    func parser(_: XMLParser, foundProcessingInstructionWithTarget _: String, data _: String?) {
        drawing = nil
        vector = nil
    }

    func parser(_: XMLParser, foundCharacters string: String) {
        if vector?.append(string) == false { vector = nil }
    }

    func parser(_: XMLParser, foundCDATA _: Data) {
        vector = nil
    }

    func parser(_: XMLParser, didEndElement _: String, namespaceURI _: String?, qualifiedName _: String?) {
        vector?.end()
    }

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
        if vector?.start(elementName, attributeDict) == false { vector = nil }
        drawing?.inspect(name: elementName, localName: localName, attributes: attributeDict)
        if rootAttributes == nil {
            isSVG = localName == "svg"
            rootAttributes = attributeDict
        }
        if localName == "script" {
            hasAuthoredScript = true
        }
        switch localName {
        case "animate", "animatemotion", "animatetransform", "set":
            hasDeclarativeAnimation = true
        default:
            break
        }
        if !hasAuthoredInteraction {
            if localName == "foreignobject" {
                hasAuthoredInteraction = true
                return
            }
            for name in attributeDict.keys {
                let attributeName = name.lowercased()
                let isLinkAttribute = localName == "a"
                    && (attributeName == "href" || attributeName == "xlink:href")
                let isInteractionAttribute = attributeName == "tabindex"
                    || attributeName.hasPrefix("on")
                    || isLinkAttribute
                if isInteractionAttribute {
                    hasAuthoredInteraction = true
                    break
                }
            }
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
