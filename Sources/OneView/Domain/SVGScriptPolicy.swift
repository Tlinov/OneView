enum SVGScriptPolicy: String, CaseIterable, Codable {
    case isolated
    case disabled

    var allowsJavaScript: Bool {
        self == .isolated
    }
}
