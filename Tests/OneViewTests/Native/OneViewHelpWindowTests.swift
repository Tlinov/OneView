import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

@Suite(.serialized, .requiresDesktop)
@MainActor
struct OneViewHelpWindowTests {
    @Test func oneReusableWindowExposesEveryAccessibleHelpSection() async throws {
        let controller = OneViewHelpWindowController()
        let window = try #require(controller.window)
        let originalWindow = window

        controller.present()
        controller.present()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(100))
        window.contentView?.layoutSubtreeIfNeeded()

        #expect(controller.window === originalWindow)
        #expect(!window.isReleasedWhenClosed)
        #expect(window.styleMask.contains(.titled))
        #expect(window.styleMask.contains(.closable))
        #expect(!window.styleMask.contains(.resizable))
        #expect(window.contentView?.bounds.size == OneViewHelpView.contentSize)
        #expect(window.title == OneViewL10n.string("help.window.title"))
        #expect(window.accessibilityTitle() == OneViewL10n.string("help.window.title"))
        #expect(window.accessibilityIdentifier() == "help.window")
        #expect(window.contentView?.accessibilityIdentifier() == "help.content")
        #expect(window.contentView?.accessibilityLabel() == OneViewL10n.string(
            "help.window.title"
        ))
        let helpEvidence = try #require(OneViewRuntimeVerification.accessibilityElement(
            identifier: "help.content",
            in: window
        ))
        #expect(helpEvidence.treeValues.contains(OneViewL10n.string("help.tagline")))

        let accessibleStrings = accessibilityStrings(in: window)
        for key in [
            "help.window.title",
            "help.tagline",
            "help.section.open.title",
            "help.section.open.body",
            "help.section.zoom.title",
            "help.section.zoom.body",
            "help.section.documents.title",
            "help.section.documents.body",
            "help.section.edit.title",
            "help.section.edit.body",
        ] {
            #expect(accessibleStrings.contains(OneViewL10n.string(key)))
        }
    }

    private func accessibilityStrings(
        in root: any NSAccessibilityProtocol
    ) -> Set<String> {
        var values: Set<String> = []
        var visited: Set<ObjectIdentifier> = []
        collectAccessibilityStrings(from: root, values: &values, visited: &visited)
        return values
    }

    private func collectAccessibilityStrings(
        from root: any NSAccessibilityProtocol,
        values: inout Set<String>,
        visited: inout Set<ObjectIdentifier>
    ) {
        let object = root as AnyObject
        guard visited.insert(ObjectIdentifier(object)).inserted else { return }
        for value in [
            root.accessibilityTitle(),
            root.accessibilityLabel(),
            root.accessibilityValue() as? String,
        ].compactMap(\.self) where !value.isEmpty {
            values.insert(value)
        }

        var children = root.accessibilityChildren() ?? []
        if let window = root as? NSWindow, let contentView = window.contentView {
            children.append(contentView)
        }
        if let view = root as? NSView {
            children.append(contentsOf: view.subviews)
        }
        for child in children {
            guard let child = child as? any NSAccessibilityProtocol else { continue }
            collectAccessibilityStrings(from: child, values: &values, visited: &visited)
        }
    }
}
