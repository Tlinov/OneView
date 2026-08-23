import AppKit
import OneView
import SwiftUI

@MainActor
final class OneViewHelpWindowController: NSWindowController {
    init() {
        let contentView = OneViewHelpHostView()
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: OneViewHelpView.contentSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.contentView = contentView
        let title = OneViewL10n.string("help.window.title")
        window.title = title
        window.setAccessibilityTitle(title)
        window.setAccessibilityIdentifier("help.window")
        window.tabbingMode = .disallowed
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.setContentSize(OneViewHelpView.contentSize)
        window.center()
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    func present() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
private final class OneViewHelpHostView: NSView {
    private let hostingView = NSHostingView(rootView: OneViewHelpView())
    private var helpElements: [NSAccessibilityElement] = []

    init() {
        super.init(frame: CGRect(origin: .zero, size: OneViewHelpView.contentSize))
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("help.content")
        setAccessibilityLabel(OneViewL10n.string("help.window.title"))
        let tagline = NSAccessibilityElement()
        tagline.setAccessibilityRole(.staticText)
        tagline.setAccessibilityIdentifier("help.tagline")
        tagline.setAccessibilityValue(OneViewL10n.string("help.tagline"))
        tagline.setAccessibilityParent(self)
        helpElements = [tagline] + OneViewHelpView.topics.enumerated().map { index, topic in
            let element = NSAccessibilityElement()
            element.setAccessibilityRole(.group)
            element.setAccessibilityIdentifier("help.topic.\(index)")
            element.setAccessibilityLabel(OneViewL10n.string(topic.titleKey))
            element.setAccessibilityValue(OneViewL10n.string(topic.bodyKey))
            element.setAccessibilityParent(self)
            return element
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    override func accessibilityChildren() -> [Any]? {
        helpElements
    }
}
