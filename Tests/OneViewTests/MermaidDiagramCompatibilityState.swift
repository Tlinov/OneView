import Foundation

struct MermaidCompatibilityRendererState: CustomStringConvertible {
    let shellLoadCount: Int
    let navigationCount: Int
    let commitCount: Int
    let engines: [String]
    let officialLoaded: Bool
    let officialBundleLoads: Int
    let diagrams: [MermaidCompatibilityDiagramState]
    let resourceURLs: [String]

    init(_ payload: [String: Any]) {
        shellLoadCount = payload["shellLoadCount"] as? Int ?? 0
        navigationCount = payload["navigationCount"] as? Int ?? 0
        commitCount = payload["commitCount"] as? Int ?? 0
        engines = payload["engines"] as? [String] ?? []
        officialLoaded = payload["officialLoaded"] as? Bool ?? false
        officialBundleLoads = (payload["renderer"] as? [String: Any])?["officialBundleLoads"] as? Int ?? 0
        diagrams = (payload["diagrams"] as? [[String: Any]] ?? []).map(MermaidCompatibilityDiagramState.init)
        resourceURLs = payload["resourceURLs"] as? [String] ?? []
    }

    var description: String {
        "commitCount=\(commitCount), engines=\(engines), officialLoaded=\(officialLoaded), " +
            "diagrams=\(diagrams.count)"
    }
}

struct MermaidCompatibilityDiagramState {
    let engine: String
    let hasShadowRoot: Bool
    let svgPresent: Bool
    let ids: [String]
    let role: String?
    let ariaLabelledBy: String?
    let title: String
    let desc: String
    let text: String
    let labels: [String]
    let svgString: String
    let cacheHit: String
    let diagnosticCodes: [String]

    init(_ payload: [String: Any]) {
        engine = payload["engine"] as? String ?? ""
        hasShadowRoot = payload["hasShadowRoot"] as? Bool ?? false
        svgPresent = payload["svgPresent"] as? Bool ?? false
        ids = payload["ids"] as? [String] ?? []
        role = payload["role"] as? String
        ariaLabelledBy = payload["ariaLabelledBy"] as? String
        title = payload["title"] as? String ?? ""
        desc = payload["desc"] as? String ?? ""
        text = payload["text"] as? String ?? ""
        labels = payload["labels"] as? [String] ?? []
        svgString = payload["svgString"] as? String ?? ""
        cacheHit = payload["cacheHit"] as? String ?? ""
        diagnosticCodes = payload["diagnosticCodes"] as? [String] ?? []
    }
}

struct MermaidThemeSnapshot {
    let commitCount: Int
    let renderCount: Int
    let cssPaper: String
    let svgByBlock: [String]
    let officialTextColor: String
    let officialShapeColor: String
    let beautifulTextColor: String
    let beautifulShapeColor: String

    init(_ payload: [String: Any]) {
        commitCount = payload["commitCount"] as? Int ?? 0
        renderCount = payload["renderCount"] as? Int ?? 0
        cssPaper = payload["cssPaper"] as? String ?? ""
        svgByBlock = payload["svgByBlock"] as? [String] ?? []
        officialTextColor = payload["officialTextColor"] as? String ?? ""
        officialShapeColor = payload["officialShapeColor"] as? String ?? ""
        beautifulTextColor = payload["beautifulTextColor"] as? String ?? ""
        beautifulShapeColor = payload["beautifulShapeColor"] as? String ?? ""
    }
}

struct MermaidAnalysisState {
    let diagramType: String
    let supported: Bool
    let fullyConsumed: Bool
    let consumedTokens: [MermaidAnalysisToken]
    let diagnosticCodes: [String]

    init(_ payload: [String: Any]) {
        diagramType = payload["diagramType"] as? String ?? ""
        supported = payload["supported"] as? Bool ?? false
        fullyConsumed = payload["fullyConsumed"] as? Bool ?? false
        consumedTokens = (payload["consumedTokens"] as? [[String: Any]] ?? []).map(MermaidAnalysisToken.init)
        diagnosticCodes = (payload["diagnostics"] as? [[String: Any]] ?? []).compactMap {
            $0["code"] as? String
        }
    }
}

struct MermaidAnalysisToken {
    let kind: String

    init(_ payload: [String: Any]) {
        kind = payload["kind"] as? String ?? ""
    }
}

struct MermaidWorkerTimeoutState {
    let engine: String
    let restarts: Int
    let running: Bool

    init(_ payload: [String: Any]) {
        engine = payload["engine"] as? String ?? ""
        let worker = payload["worker"] as? [String: Any] ?? [:]
        restarts = worker["restarts"] as? Int ?? 0
        running = worker["running"] as? Bool ?? true
    }
}

struct MermaidWorkerSupersessionState {
    let engine: String
    let staleCode: String
    let elapsedMilliseconds: Double
    let timeoutMilliseconds: Double
    let officialBundleLoads: Int
    let generation: Int
    let restarts: Int
    let running: Bool

    init(_ payload: [String: Any]) {
        engine = payload["engine"] as? String ?? ""
        staleCode = payload["staleCode"] as? String ?? ""
        elapsedMilliseconds = payload["elapsedMS"] as? Double ?? .infinity
        timeoutMilliseconds = payload["timeoutMS"] as? Double ?? 0
        officialBundleLoads = payload["officialBundleLoads"] as? Int ?? 0
        let worker = payload["worker"] as? [String: Any] ?? [:]
        generation = worker["generation"] as? Int ?? 0
        restarts = worker["restarts"] as? Int ?? 0
        running = worker["running"] as? Bool ?? false
    }
}

struct MermaidCompatibilityHarnessError: Error, CustomStringConvertible {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var description: String {
        message
    }
}
