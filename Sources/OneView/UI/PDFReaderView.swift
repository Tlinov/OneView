import SwiftUI

/// The same reader surface for the application and interactive OneViewKit hosts.
package struct PDFReaderView: View {
    @ObservedObject private var presentation: PDFPresentationController
    private let canvas: PDFDocumentViewport
    private let showsControls: Bool
    @State private var showsNavigation = false
    @State private var navigationTab = 0
    @State private var showsPageEntry = false
    @State private var pageInput = ""
    @State private var pageError = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @FocusState private var pageFocused: Bool

    package init(presentation: PDFPresentationController, canvas: PDFDocumentViewport, showsControls: Bool = true) {
        self.presentation = presentation
        self.canvas = canvas
        self.showsControls = showsControls
    }

    package var body: some View {
        GeometryReader { geometry in
            let usesPopover = geometry.size.width < 541
            VStack(spacing: 0) {
                if showsControls {
                    toolbar(usesPopover: usesPopover, compact: geometry.size.width < 300)
                }
                if presentation.showsSearch { searchBar }
                HStack(spacing: 0) {
                    if showsControls, showsNavigation, !usesPopover {
                        navigation.frame(width: 180)
                        Divider()
                    }
                    canvas.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func toolbar(usesPopover: Bool, compact: Bool) -> some View {
        HStack(spacing: 12) {
            Button { showsNavigation.toggle() } label: { Image(systemName: "sidebar.left") }
                .help(OneViewL10n.string("pdf.navigation"))
                .accessibilityLabel(OneViewL10n.string("pdf.navigation"))
                .accessibilityIdentifier("viewer.pdf.navigation")
                .popover(isPresented: Binding(get: { usesPopover && showsNavigation }, set: { showsNavigation = $0 })) {
                    navigation.frame(width: 220, height: 360)
                }
            Button {
                pageInput = String(presentation.pageIndex + 1)
                pageError = false
                showsPageEntry = true
            } label: {
                Text(OneViewL10n.string("pdf.page_position", presentation.pageIndex + 1, presentation.pageCount))
                    .monospacedDigit()
            }
            .accessibilityIdentifier("viewer.pdf.pageNumber")
            .popover(isPresented: $showsPageEntry) { pageEntry }
            Spacer(minLength: 0)
            if !compact {
                Text(presentation.scale, format: .percent.precision(.fractionLength(0)))
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            Button { presentation.openSearch() } label: { Image(systemName: "magnifyingglass") }
                .help(OneViewL10n.string("pdf.search_hint")).accessibilityLabel(OneViewL10n.string("pdf.search"))
            Menu {
                Button(OneViewL10n.string("pdf.fit_page") + " (⌘0)") { presentation.fitPage() }
                Button("100% (⌘1)") { presentation.setScale(1) }
                Button(OneViewL10n.string("pdf.fit_width") + " (⌘2)") { presentation.fitWidth() }
                Divider()
                Button(OneViewL10n.string("pdf.back") + " (⌘[)") { presentation.goBack() }
                    .disabled(!presentation.canGoBack)
                Button(OneViewL10n.string("pdf.forward") + " (⌘])") { presentation.goForward() }
                    .disabled(!presentation.canGoForward)
                Divider()
                Button(OneViewL10n.string("pdf.print") + " (⌘P)") { presentation.printDocument() }
                    .disabled(!presentation.allowsPrinting)
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel(OneViewL10n.string("pdf.actions"))
        }
        .buttonStyle(.plain)
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(.bar)
    }

    private var pageEntry: some View {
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
        .onExitCommand { showsPageEntry = false }
    }

    private func submitPage() {
        guard presentation.enterPageNumber(pageInput) else { pageError = true; return }
        showsPageEntry = false
        pageFocused = false
        presentation.canvasView.window?.makeFirstResponder(presentation.canvasView.pdfView)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            TextField(OneViewL10n.string("pdf.search_placeholder"), text: $query)
                .textFieldStyle(.roundedBorder).focused($searchFocused)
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
        .buttonStyle(.plain).padding(8).background(.bar)
        .task(id: presentation.searchFocusRequest) {
            // Focus belongs to the mounted input, after SwiftUI has attached
            // its native field. Requesting it from the visibility change can
            // precede that attachment and leave the file button as responder.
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

    private var navigation: some View {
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
                }.listStyle(.sidebar)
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
