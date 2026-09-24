import AppKit
import Foundation
import OneView

extension OneViewRuntimeVerification {
    static func modelEvidence(for viewer: ViewerModel) -> ModelEvidence {
        let state: String
        let visibleAsset: String?
        let stateMessage: String?
        switch viewer.state {
        case .empty:
            state = "empty"
            visibleAsset = nil
            stateMessage = nil
        case let .presented(asset, _):
            state = "presented"
            visibleAsset = asset.name
            stateMessage = nil
        case let .failed(asset, message):
            state = "failed"
            visibleAsset = asset.name
            stateMessage = message
        }
        return ModelEvidence(
            state: state,
            visibleAsset: visibleAsset,
            pendingAsset: viewer.pendingAsset?.name,
            replacementFailureAsset: viewer.replacementFailure?.asset.name,
            message: viewer.replacementFailure?.message ?? stateMessage
        )
    }

    static func size(_ window: NSWindow) -> CGSize {
        window.contentRect(forFrameRect: window.frame).size
    }

    static func accessibilityElement(
        identifier: String,
        in root: any NSAccessibilityProtocol
    ) -> AccessibilityElementEvidence? {
        var visited: Set<ObjectIdentifier> = []
        guard let element = findAccessibilityElement(
            identifier: identifier,
            in: root,
            visited: &visited
        ) else { return nil }
        let role = element.accessibilityRole()?.rawValue ?? ""
        guard !role.isEmpty else { return nil }
        var values: Set<String> = []
        visited.removeAll(keepingCapacity: true)
        collectAccessibilityValues(from: element, values: &values, visited: &visited)
        return AccessibilityElementEvidence(
            identifier: element.accessibilityIdentifier() ?? "",
            role: role,
            label: accessibilityText(element, selector: #selector(NSAccessibilityProtocol.accessibilityLabel)),
            title: accessibilityText(element, selector: #selector(NSAccessibilityProtocol.accessibilityTitle)),
            value: accessibilityString(element.accessibilityValue()),
            treeValues: values.sorted()
        )
    }

    static func menuTitles(in menu: NSMenu) -> [String] {
        var titles: [String] = []
        for item in menu.items {
            if !item.title.isEmpty { titles.append(item.title) }
            if let submenu = item.submenu {
                titles.append(contentsOf: menuTitles(in: submenu))
            }
        }
        return Array(Set(titles)).sorted()
    }

    static func activeLanguage() -> String {
        Locale.preferredLanguages.first?
            .lowercased()
            .split(whereSeparator: { $0 == "-" || $0 == "_" })
            .first.map(String.init) ?? "en"
    }
}

private extension OneViewRuntimeVerification {
    static func findAccessibilityElement(
        identifier: String,
        in root: any NSAccessibilityProtocol,
        visited: inout Set<ObjectIdentifier>
    ) -> (any NSAccessibilityProtocol)? {
        let object = root as AnyObject
        guard visited.insert(ObjectIdentifier(object)).inserted else { return nil }
        if root.accessibilityIdentifier() == identifier { return root }
        for child in accessibilityChildren(of: root) {
            if let match = findAccessibilityElement(
                identifier: identifier,
                in: child,
                visited: &visited
            ) {
                return match
            }
        }
        return nil
    }

    static func collectAccessibilityValues(
        from root: any NSAccessibilityProtocol,
        values: inout Set<String>,
        visited: inout Set<ObjectIdentifier>
    ) {
        let object = root as AnyObject
        guard visited.insert(ObjectIdentifier(object)).inserted else { return }
        for value in [
            accessibilityText(root, selector: #selector(NSAccessibilityProtocol.accessibilityTitle)),
            accessibilityText(root, selector: #selector(NSAccessibilityProtocol.accessibilityLabel)),
            accessibilityString(root.accessibilityValue()),
        ].compactMap(\.self) where !value.isEmpty {
            values.insert(value)
        }
        for child in accessibilityChildren(of: root) {
            collectAccessibilityValues(from: child, values: &values, visited: &visited)
        }
    }

    static func accessibilityChildren(
        of root: any NSAccessibilityProtocol
    ) -> [any NSAccessibilityProtocol] {
        var children = root.accessibilityChildren() ?? []
        if let window = root as? NSWindow, let contentView = window.contentView {
            children.append(contentView)
        }
        if let view = root as? NSView {
            children.append(contentsOf: view.subviews)
        }
        return children.compactMap { $0 as? any NSAccessibilityProtocol }
    }

    /// WebKit accessibility elements can return attributed titles even though
    /// AppKit declares NSString. Read the Objective-C value before bridging it;
    /// an unconditional Swift String bridge throws outside Swift error handling.
    internal static func accessibilityText(_ element: AnyObject, selector: Selector) -> String? {
        guard let object = element as? NSObject, object.responds(to: selector) else { return nil }
        return accessibilityString(object.perform(selector)?.takeUnretainedValue())
    }

    static func accessibilityString(_ value: Any?) -> String? {
        switch value {
        case let value as String:
            value
        case let value as NSAttributedString:
            value.string
        case let value as NSNumber:
            value.stringValue
        default:
            nil
        }
    }
}

extension OneViewRuntimeVerification {
    enum ViewerStageName: String {
        case coldLoading
        case coldFailure
        case committed
        case hotReplacementFailure
    }

    struct ViewerStageExpectation {
        let name: ViewerStageName
        let elementIdentifier: String
        let model: ModelEvidence
        let size: CGSize?
        let values: [String]
    }

    struct Receipt: Encodable {
        let schemaVersion: Int
        let language: String
        let menuTitles: [String]
        let viewerStages: [ViewerStageEvidence]
        let svgSecurity: SVGSecurityEvidence
        let settingsTabs: [SettingsTabEvidence]
        let help: InterfaceEvidence
    }

    struct SVGSecurityEvidence: Encodable {
        let fileName: String
        let model: ModelEvidence
        let siblingStyle: String
        let authoredScript: String
        let interactionCount: Int
        let networkControlResult: String
        let networkResult: String
        let topLevelProtocol: String
        let windowAccessibility: AccessibilityElementEvidence
    }

    struct ViewerStageEvidence: Encodable {
        let name: String
        let model: ModelEvidence
        let viewerContentSize: Size
        let windowAccessibility: AccessibilityElementEvidence
        let accessibility: AccessibilityElementEvidence
    }

    struct ModelEvidence: Encodable, Equatable {
        let state: String
        let visibleAsset: String?
        let pendingAsset: String?
        let replacementFailureAsset: String?
        let message: String?
    }

    struct AuxiliaryEvidence {
        let settingsTabs: [SettingsTabEvidence]
        let help: InterfaceEvidence
    }

    struct SettingsTabEvidence: Encodable {
        let name: String
        let interface: InterfaceEvidence
    }

    struct InterfaceEvidence: Encodable {
        let contentSize: Size
        let windowAccessibility: AccessibilityElementEvidence
        let accessibility: AccessibilityElementEvidence
    }

    struct AccessibilityElementEvidence: Encodable {
        let identifier: String
        let role: String
        let label: String?
        let title: String?
        let value: String?
        let treeValues: [String]
    }

    struct Size: Encodable {
        let width: Double
        let height: Double

        init(_ size: CGSize) {
            width = size.width
            height = size.height
        }
    }
}

extension CGSize {
    func isApproximatelyEqual(to other: CGSize) -> Bool {
        abs(width - other.width) <= 0.5 && abs(height - other.height) <= 0.5
    }
}
