import SwiftUI

/// The same full-bleed reader for the application and interactive OneViewKit hosts.
package struct PDFReaderView<Chrome: View>: View {
    @ObservedObject private var presentation: PDFPresentationController
    private let canvas: PDFDocumentViewport
    private let showsControls: Bool
    private let chrome: (PDFReaderControls) -> Chrome
    @State private var showsNavigation = false
    @State private var navigationTab = 0
    @State private var showsPageEntry = false
    @State private var query = ""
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
        GeometryReader { geometry in
            let usesPopover = geometry.size.width < 541
            HStack(spacing: 0) {
                if showsControls, showsNavigation, !usesPopover {
                    PDFReaderNavigation(presentation: presentation, navigationTab: $navigationTab)
                        .padding(.top, 58)
                        .frame(width: 180)
                    Divider()
                }
                canvas.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .topTrailing) {
                        if presentation.showsSearch {
                            searchBar.padding(.horizontal, 12).padding(.top, showsControls ? 62 : 12)
                        }
                    }
            }
            .overlay(alignment: .top) {
                if showsControls {
                    chrome(PDFReaderControls(
                        presentation: presentation, showsNavigation: $showsNavigation,
                        navigationTab: $navigationTab, usesPopover: usesPopover, showsPageEntry: $showsPageEntry
                    ))
                }
            }
            .accessibilityElement(children: .contain)
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(OneViewL10n.string("pdf.search_placeholder"), text: $query)
                .textFieldStyle(.plain).focused($searchFocused)
                .frame(minWidth: 72, idealWidth: 170, maxWidth: 240)
                .onChange(of: query) { _, query in presentation.search(query) }
                .onSubmit { presentation.nextSearchResult(forward: !searchBackwards) }
                .onExitCommand { presentation.closeSearch() }
            Text(searchStatus).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Button { presentation.nextSearchResult(forward: false) } label: { Image(systemName: "chevron.up") }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .help(OneViewL10n.string("pdf.previous_match_hint")).disabled(presentation.searchResults.isEmpty)
            Button { presentation.nextSearchResult() } label: { Image(systemName: "chevron.down") }
                .keyboardShortcut("g", modifiers: .command)
                .help(OneViewL10n.string("pdf.next_match_hint")).disabled(presentation.searchResults.isEmpty)
            Button { presentation.closeSearch() } label: { Image(systemName: "xmark") }
                .accessibilityLabel(OneViewL10n.string("pdf.close_search"))
        }
        .buttonStyle(.plain).font(.system(size: 12))
        .padding(12).glassEffect(.regular.interactive(), in: Capsule())
        .environment(\.colorScheme, .light)
        .task(id: presentation.searchFocusRequest) {
            searchFocused = false
            await Task.yield()
            searchFocused = true
        }
    }

    private var searchBackwards: Bool {
        NSApp.currentEvent?.modifierFlags.contains(.shift) == true
    }

    private var searchStatus: String {
        if query.isEmpty { return "" }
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
                .glassEffect(.regular.interactive(), in: Capsule())
        }
        .padding(12).environment(\.colorScheme, .dark)
    }
}

/// Inline controls and menu commands can share the application's one file capsule.
package struct PDFReaderControls: View {
    @ObservedObject var presentation: PDFPresentationController
    @Binding var showsNavigation: Bool
    @Binding var navigationTab: Int
    let usesPopover: Bool
    @Binding var showsPageEntry: Bool

    package var body: some View {
        HStack(spacing: 8) {
            inlineControls
            Menu { actions } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(OneViewL10n.string("pdf.actions"))
        }.buttonStyle(.plain).font(.system(size: 12))
    }

    package var inlineControls: some View {
        PDFReaderInlineControls(
            presentation: presentation, showsNavigation: $showsNavigation,
            navigationTab: $navigationTab, usesPopover: usesPopover, showsPageEntry: $showsPageEntry
        )
    }

    package var actions: some View {
        PDFReaderActions(presentation: presentation)
    }
}

/// These pieces are also mounted inside the shared file capsule. Observe the
/// native owner on the rendered view, rather than on an unmounted control value.
private struct PDFReaderInlineControls: View {
    @ObservedObject var presentation: PDFPresentationController
    @Binding var showsNavigation: Bool
    @Binding var navigationTab: Int
    let usesPopover: Bool
    @Binding var showsPageEntry: Bool

    var body: some View {
        HStack(spacing: 8) {
            Button { showsNavigation.toggle() } label: {
                Image(systemName: "sidebar.left").frame(width: 28, height: 28)
            }
            .keyboardShortcut("s", modifiers: [.command, .control])
            .help(OneViewL10n.string("pdf.navigation"))
            .accessibilityLabel(OneViewL10n.string("pdf.navigation"))
            .accessibilityIdentifier("viewer.pdf.navigation")
            .popover(isPresented: Binding(get: { usesPopover && showsNavigation }, set: { showsNavigation = $0 })) {
                PDFReaderNavigation(presentation: presentation, navigationTab: $navigationTab)
                    .frame(width: 220, height: 360)
            }
            Button {
                showsPageEntry = true
            } label: {
                Text(OneViewL10n.string("pdf.page_position", presentation.pageIndex + 1, presentation.pageCount))
                    .monospacedDigit().lineLimit(1).fixedSize().frame(height: 28)
            }
            .accessibilityIdentifier("viewer.pdf.pageNumber")
            .popover(isPresented: $showsPageEntry) {
                PDFReaderPageEntry(presentation: presentation, isPresented: $showsPageEntry)
            }
        }.buttonStyle(.plain).font(.system(size: 12))
    }
}

private struct PDFReaderActions: View {
    @ObservedObject var presentation: PDFPresentationController

    var body: some View {
        Group {
            Text(presentation.scale, format: .percent.precision(.fractionLength(0)))
            Button(OneViewL10n.string("pdf.search_hint")) { presentation.openSearch() }
            Button(OneViewL10n.string("pdf.fit_page") + " (⌘0)") { presentation.fitPage() }
            Button("100% (⌘1)") { presentation.setScale(1) }
            Button(OneViewL10n.string("pdf.fit_width") + " (⌘2)") { presentation.fitWidth() }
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

private struct PDFReaderPageEntry: View {
    let presentation: PDFPresentationController
    @Binding var isPresented: Bool
    @State private var pageInput: String
    @State private var pageError = false
    @FocusState private var pageFocused: Bool

    init(presentation: PDFPresentationController, isPresented: Binding<Bool>) {
        self.presentation = presentation
        _isPresented = isPresented
        _pageInput = State(initialValue: String(presentation.pageIndex + 1))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(OneViewL10n.string("pdf.page_range", presentation.pageCount))
            TextField(OneViewL10n.string("pdf.page_input"), text: $pageInput)
                .textFieldStyle(.roundedBorder).focused($pageFocused)
                .onSubmit(submitPage)
            if pageError {
                Text(OneViewL10n.string("pdf.page_error", presentation.pageCount))
                    .foregroundStyle(.red).font(.caption)
            }
            Button(OneViewL10n.string("pdf.go"), action: submitPage)
                .keyboardShortcut(.defaultAction)
        }
        .padding(16).frame(width: 230)
        .task {
            await Task.yield()
            pageFocused = true
        }
        .onExitCommand { isPresented = false }
    }

    private func submitPage() {
        guard presentation.enterPageNumber(pageInput) else { pageError = true; return }
        isPresented = false
        pageFocused = false
        presentation.canvasView.window?.makeFirstResponder(presentation.canvasView.pdfView)
    }
}

private struct PDFReaderNavigation: View {
    @ObservedObject var presentation: PDFPresentationController
    @Binding var navigationTab: Int
    var body: some View {
        VStack(spacing: 0) {
            Picker(OneViewL10n.string("pdf.navigation_label"), selection: $navigationTab) {
                Text(OneViewL10n.string("pdf.pages")).tag(0)
                Text(OneViewL10n.string("pdf.outline")).tag(1)
            }.pickerStyle(.segmented).labelsHidden().fixedSize(horizontal: false, vertical: true).padding(8)
                .accessibilityIdentifier("viewer.pdf.navigation.mode")
            if navigationTab == 0 {
                PDFReaderThumbnails(presentation: presentation)
            } else if presentation.outline.isEmpty {
                Text(OneViewL10n.string("pdf.no_outline")).foregroundStyle(.secondary).padding()
                Spacer()
            } else {
                List {
                    OutlineGroup(presentation.outline, children: \.children) { item in
                        Button {
                            if let destination = item.destination { presentation.go(to: destination) }
                        } label: {
                            Text(item.title)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(item.title)
                        .accessibilityIdentifier("viewer.pdf.outline\(item.id)")
                        .disabled(item.destination == nil)
                    }
                }.listStyle(.sidebar).scrollIndicators(.hidden)
            }
        }.frame(maxHeight: .infinity, alignment: .top).background(.bar)
    }
}

private struct PDFReaderThumbnails: View {
    @ObservedObject var presentation: PDFPresentationController

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(0 ..< presentation.pageCount, id: \.self) { index in
                        PDFReaderThumbnail(presentation: presentation, index: index)
                            .id(index)
                    }
                }.padding(12)
            }
            .scrollIndicators(.hidden)
            .onAppear { proxy.scrollTo(presentation.pageIndex, anchor: .center) }
            .onChange(of: presentation.pageIndex) { _, index in proxy.scrollTo(index, anchor: .center) }
        }
    }
}

private struct PDFReaderThumbnail: View {
    @ObservedObject var presentation: PDFPresentationController
    let index: Int
    @State private var thumbnail: NSImage?

    var body: some View {
        Button { presentation.selectPage(at: index) } label: {
            VStack(spacing: 5) {
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().scaledToFit().frame(maxHeight: 150)
                } else {
                    Rectangle().fill(.quaternary).frame(height: 120)
                }
                Text("\(index + 1)").font(.caption).monospacedDigit()
            }
            .padding(6)
            .background(
                presentation.pageIndex == index ? Color.accentColor.opacity(0.18) : .clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(OneViewL10n.string("pdf.page_label", index + 1))
        .task { thumbnail = presentation.thumbnail(at: index) }
    }
}
