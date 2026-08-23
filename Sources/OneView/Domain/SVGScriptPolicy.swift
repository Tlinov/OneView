package enum SVGScriptPolicy: String, CaseIterable, Codable {
    case isolated
    case disabled

    package var allowsJavaScript: Bool {
        self == .isolated
    }
}
