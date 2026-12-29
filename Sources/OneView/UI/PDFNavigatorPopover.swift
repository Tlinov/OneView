import PDFKit
import SwiftUI

struct PDFNavigatorOutlineRow: Identifiable {
    let id: String
    let title: String
    let depth: Int
    let pageIndex: Int?
    let destination: PDFDestination?
}

/// Transient popover attached to the existing `14 / 48` page indicator (`⌘J`):
/// accepts either a 1-based page number or a live filter over the document's
/// `PDFOutline` section tree, adding zero permanent chrome.
struct PDFNavigatorPopover: View {
    @ObservedObject var presentation: PDFPresentationController
    @State private var query = ""
    @FocusState private var fieldFocused: Bool

    private var filteredRows: [PDFNavigatorOutlineRow] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, Int(trimmed) == nil else {
            return presentation.outlineRows
        }
        return presentation.outlineRows.filter { row in
            row.title.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        let rows = filteredRows
        VStack(spacing: 0) {
            inputHeader
            if !rows.isEmpty {
                Divider().opacity(0.5)
                outlineList(rows, activeRowID: presentation.activeOutlineRowID)
            }
        }
        .frame(width: presentation.outlineRows.isEmpty ? 228 : 308)
        .onAppear {
            query = ""
            Task { @MainActor in
                await Task.yield()
                fieldFocused = true
            }
        }
        .onExitCommand {
            presentation.closeNavigator()
        }
    }

    private var inputHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: presentation.outlineRows.isEmpty ? "number" : "list.bullet.indent")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            TextField(
                OneViewL10n.string("pdf.navigator_placeholder"),
                text: $query
            )
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .focused($fieldFocused)
            .onSubmit(submitQuery)

            Text("\(presentation.pageIndex + 1)/\(presentation.pageCount)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func outlineList(_ rows: [PDFNavigatorOutlineRow], activeRowID: String?) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(rows) { row in
                        outlineButton(for: row, isCurrent: row.id == activeRowID)
                            .id(row.id)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
            }
            .frame(maxHeight: 332)
            .onAppear {
                if let activeRowID {
                    proxy.scrollTo(activeRowID, anchor: .center)
                }
            }
        }
    }

    private func outlineButton(for row: PDFNavigatorOutlineRow, isCurrent: Bool) -> some View {
        Button {
            presentation.navigateFromOutlineRow(row)
        } label: {
            HStack(spacing: 8) {
                Text(row.title)
                    .font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                    .padding(.leading, CGFloat(min(row.depth, 4)) * 12)

                Spacer(minLength: 6)

                if let pageIndex = row.pageIndex {
                    Text("\(pageIndex + 1)")
                        .font(.system(size: 11, weight: isCurrent ? .semibold : .regular).monospacedDigit())
                        .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isCurrent ? Color.accentColor.opacity(0.13) : Color.clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    static func pageIndex(for number: Int, pageCount: Int) -> Int? {
        guard number > 0, pageCount > 0 else { return nil }
        return min(number, pageCount) - 1
    }

    private func submitQuery() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            presentation.closeNavigator()
            return
        }
        if let oneBasedPage = Int(trimmed) {
            guard let clamped = Self.pageIndex(for: oneBasedPage, pageCount: presentation.pageCount) else { return }
            presentation.jumpToPageRecordingHistory(at: clamped)
            presentation.closeNavigator()
            return
        }
        if let firstMatch = filteredRows.first {
            presentation.navigateFromOutlineRow(firstMatch)
        }
    }
}
