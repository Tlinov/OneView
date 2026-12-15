import SwiftUI

/// The same full-bleed reader for the application and interactive OneViewKit hosts.
package struct PDFReaderView<Chrome: View>: View {
    @ObservedObject private var presentation: PDFPresentationController
    private let canvas: PDFDocumentViewport
    private let showsControls: Bool
    private let chrome: (PDFReaderControls) -> Chrome
    @FocusState private var searchFocused: Bool

    package init(
        presentation: PDFPresentationController,
        canvas: PDFDocumentViewport,
        showsControls: Bool = true,
        @ViewBuilder chrome: @escaping (PDFReaderControls) -> Chrome
    ) {
        self.presentation = presentation
        self.canvas = canvas
        self.showsControls = showsControls
        self.chrome = chrome
    }

    package var body: some View {
        canvas.frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                GeometryReader { proxy in
                    PDFLinkPreviewOverlay(
                        controller: presentation.linkPreview,
                        containerSize: proxy.size,
                        onNavigate: { presentation.navigateToPreviewItem($0) }
                    )
                }
            }
            .overlay(alignment: .trailing) {
                ObservedDocumentScrollbar(
                    indicator: presentation.scrollIndicator,
                    tone: .lightDocument,
                    topInset: 14,
                    bottomInset: 14,
                    onScrollToOffset: { presentation.scrollToVerticalOffset($0) }
                )
            }
            .overlay(alignment: .topTrailing) {
                if presentation.showsSearch {
                    searchBar.padding(.horizontal, 12).padding(.top, showsControls ? 44 : 12)
                }
            }
            .overlay(alignment: .top) {
                Group {
                    if showsControls || presentation.showsNavigator {
                        chrome(PDFReaderControls(presentation: presentation))
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.18), value: showsControls || presentation.showsNavigator)
            }
            .accessibilityElement(children: .contain)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(OneViewL10n.string("pdf.search_placeholder"), text: Binding(
                get: { presentation.searchQuery },
                set: { presentation.search($0) }
            ))
            .textFieldStyle(.plain).focused($searchFocused)
            .frame(minWidth: 72, idealWidth: 170, maxWidth: 240)
            .onSubmit { presentation.nextSearchResult(forward: !searchBackwards) }
            .onExitCommand { presentation.closeSearch() }
            Text(searchStatus).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Button { presentation.nextSearchResult(forward: false) } label: { Image(systemName: "chevron.up") }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .accessibilityLabel(OneViewL10n.string("pdf.previous_match_hint"))
                .help(OneViewL10n.string("pdf.previous_match_hint")).disabled(presentation.searchResults.isEmpty)
            Button { presentation.nextSearchResult() } label: { Image(systemName: "chevron.down") }
                .keyboardShortcut("g", modifiers: .command)
                .accessibilityLabel(OneViewL10n.string("pdf.next_match_hint"))
                .help(OneViewL10n.string("pdf.next_match_hint")).disabled(presentation.searchResults.isEmpty)
            Button { presentation.closeSearch() } label: { Image(systemName: "xmark") }
                .accessibilityLabel(OneViewL10n.string("pdf.close_search"))
        }
        .buttonStyle(.plain).font(.system(size: 12))
        .padding(.horizontal, 12).padding(.vertical, 8)
        .modifier(PDFGlassCapsuleStyle())
        .task(id: presentation.searchFocusRequest) {
            searchFocused = false
            await Task.yield()
            guard !Task.isCancelled, presentation.showsSearch else { return }
            searchFocused = true
        }
    }

    private var searchBackwards: Bool {
        NSApp.currentEvent?.modifierFlags.contains(.shift) == true
    }

    private var searchStatus: String {
        if presentation.searchQuery.isEmpty { return "" }
        if presentation.isSearching { return OneViewL10n.string("pdf.searching") }
        if presentation.searchResults.isEmpty { return OneViewL10n.string("pdf.no_matches") }
        return "\((presentation.searchResultIndex ?? 0) + 1)/\(presentation.searchResults.count)"
    }
}

package extension PDFReaderView where Chrome == PDFReaderOverlay {
    init(presentation: PDFPresentationController, canvas: PDFDocumentViewport, showsControls: Bool = true) {
        self.init(presentation: presentation, canvas: canvas, showsControls: showsControls) {
            PDFReaderOverlay(controls: $0)
        }
    }
}

package struct PDFReaderOverlay: View {
    let controls: PDFReaderControls
    package var body: some View {
        HStack {
            Spacer(minLength: 0)
            controls
                .padding(.horizontal, 12).padding(.vertical, 8)
                .modifier(PDFGlassCapsuleStyle())
        }
        .padding(12)
    }
}

private struct PDFGlassCapsuleStyle: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content
            .background {
                if reduceTransparency {
                    Capsule().fill(Color(nsColor: .windowBackgroundColor))
                } else {
                    Color.clear.glassEffect(
                        .regular.tint(Color(nsColor: .windowBackgroundColor).opacity(0.78)),
                        in: Capsule()
                    )
                }
            }
            .overlay {
                Capsule()
                    .stroke(Color.primary.opacity(0.11), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.06), radius: 3, x: 0, y: 1)
            .shadow(color: .black.opacity(0.12), radius: 12, x: 0, y: 4)
    }
}

/// Inline controls and menu commands can share the application's one file capsule.
package struct PDFReaderControls: View {
    @ObservedObject var presentation: PDFPresentationController

    package var body: some View {
        HStack(spacing: 8) {
            inlineControls
            Menu { actions } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(OneViewL10n.string("pdf.actions"))
        }.buttonStyle(.plain).font(.system(size: 12))
    }

    package var inlineControls: some View {
        PDFReaderInlineControls(presentation: presentation)
    }

    package var actions: some View {
        PDFReaderActions(presentation: presentation)
    }
}

/// These pieces are also mounted inside the shared file capsule. Observe the
/// native owner on the rendered view, rather than on an unmounted control value.
private struct PDFReaderInlineControls: View {
    @ObservedObject var presentation: PDFPresentationController
    @State private var isHovered = false

    var body: some View {
        Button {
            presentation.toggleNavigator()
        } label: {
            Text(OneViewL10n.string("pdf.page_position", presentation.pageIndex + 1, presentation.pageCount))
                .font(.system(size: 12))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 6)
                .frame(height: 22)
                .background(
                    isHovered || presentation.showsNavigator ? Color.primary.opacity(0.08) : Color.clear,
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .frame(height: 28)
        .onHover { isHovered = $0 }
        .help(OneViewL10n.string("pdf.go_to_page_or_section") + " (⌘J)")
        .accessibilityIdentifier("viewer.pdf.pageNumber")
        .popover(isPresented: $presentation.showsNavigator, arrowEdge: .bottom) {
            PDFNavigatorPopover(presentation: presentation)
        }
    }
}

private struct PDFReaderActions: View {
    @ObservedObject var presentation: PDFPresentationController

    var body: some View {
        Group {
            Text(presentation.scale, format: .percent.precision(.fractionLength(0)))
            Button(OneViewL10n.string("pdf.search_hint")) { presentation.openSearch() }
            Button(OneViewL10n.string("pdf.go_to_page_or_section") + " (⌘J)") { presentation.openNavigator() }
            Button(OneViewL10n.string("pdf.fit_page") + " (⌘0)") { presentation.fitPage() }
            Button("100% (⌘1)") { presentation.showActualSize() }
            Button(OneViewL10n.string("pdf.fit_width") + " (⌘2)") { presentation.fitWidth() }
            Button(OneViewL10n.string("pdf.fit_text") + " (⌘3)") { presentation.fitTextColumn() }
            Divider()
            Button(OneViewL10n.string("pdf.back") + " (⌘[)") { presentation.goBack() }
                .disabled(!presentation.canGoBack)
            Button(OneViewL10n.string("pdf.forward") + " (⌘])") { presentation.goForward() }
                .disabled(!presentation.canGoForward)
            Button(OneViewL10n.string("pdf.print") + " (⌘P)") { presentation.printDocument() }
                .disabled(!presentation.allowsPrinting)
        }
    }
}
