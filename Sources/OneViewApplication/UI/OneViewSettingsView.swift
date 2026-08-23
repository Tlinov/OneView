import Observation
import OneView
import SwiftUI

enum OneViewSettingsTab: Hashable {
    case viewing
    case files
}

@MainActor
@Observable
final class OneViewSettingsSelection {
    var selectedTab: OneViewSettingsTab

    init(selectedTab: OneViewSettingsTab = .viewing) {
        self.selectedTab = selectedTab
    }
}

struct OneViewSettingsView: View {
    static let contentSize = CGSize(width: 580, height: 430)

    @Bindable var preferences: OneViewPreferences
    @Bindable var associations: DefaultApplicationAssociationService
    @Bindable var selection: OneViewSettingsSelection
    let associationsDidChange: () -> Void

    @State private var showsResetConfirmation = false

    init(
        preferences: OneViewPreferences,
        associations: DefaultApplicationAssociationService,
        selection: OneViewSettingsSelection,
        associationsDidChange: @escaping () -> Void
    ) {
        self.preferences = preferences
        self.associations = associations
        self.selection = selection
        self.associationsDidChange = associationsDidChange
    }

    var body: some View {
        TabView(selection: $selection.selectedTab) {
            Tab(OneViewL10n.string("settings.tab.viewing"), systemImage: "play.rectangle", value: .viewing) {
                viewingSettings
            }
            Tab(OneViewL10n.string("settings.tab.files"), systemImage: "folder", value: .files) {
                fileSettings
            }
        }
        .frame(width: Self.contentSize.width, height: Self.contentSize.height)
        .alert(OneViewL10n.string("settings.reset.title"), isPresented: $showsResetConfirmation) {
            Button(OneViewL10n.string("settings.reset.action"), role: .destructive) {
                preferences.resetBehavior()
            }
            Button(OneViewL10n.string("common.cancel"), role: .cancel) {}
        } message: {
            Text(OneViewL10n.string("settings.reset.message"))
        }
    }

    private var viewingSettings: some View {
        Form {
            Section(OneViewL10n.string("settings.section.window")) {
                Toggle(
                    OneViewL10n.string("settings.window.fit_each_file"),
                    isOn: fitsWindowOnFileChange
                )
            }

            Section(OneViewL10n.string("settings.section.zoom")) {
                Picker(OneViewL10n.string("settings.zoom.label"), selection: $preferences.zoomBehavior) {
                    Text(OneViewL10n.string("settings.zoom.window_then_canvas"))
                        .tag(ViewerZoomBehavior.windowThenCanvas)
                    Text(OneViewL10n.string("settings.zoom.canvas_only"))
                        .tag(ViewerZoomBehavior.canvasOnly)
                }
                .pickerStyle(.menu)
            }

            Section(OneViewL10n.string("settings.section.playback")) {
                Toggle(
                    OneViewL10n.string("settings.playback.animations"),
                    isOn: $preferences.autoplayAnimations
                )
                Toggle(
                    OneViewL10n.string("settings.playback.video"),
                    isOn: $preferences.autoplayVideos
                )
                Toggle(
                    OneViewL10n.string("settings.playback.svg_scripts"),
                    isOn: executesEmbeddedSVGScripts
                )
            }

            Section(OneViewL10n.string("settings.section.gestures")) {
                Toggle(
                    OneViewL10n.string("settings.gestures.single_click"),
                    isOn: $preferences.singleClickTogglesChrome
                )
                Toggle(
                    OneViewL10n.string("settings.gestures.horizontal"),
                    isOn: $preferences.horizontalSwipeNavigation
                )
                Toggle(
                    OneViewL10n.string("settings.gestures.vertical"),
                    isOn: $preferences.verticalPageSwipeNavigation
                )
            }

            Section {
                Button(OneViewL10n.string("settings.reset.button")) {
                    showsResetConfirmation = true
                }
            }
        }
        .formStyle(.columns)
        .scenePadding()
    }

    private var fitsWindowOnFileChange: Binding<Bool> {
        Binding(
            get: { preferences.windowBrowsingBehavior == .fitEachFile },
            set: { preferences.windowBrowsingBehavior = $0 ? .fitEachFile : .keepSize }
        )
    }

    private var executesEmbeddedSVGScripts: Binding<Bool> {
        Binding(
            get: { preferences.svgScriptPolicy.allowsJavaScript },
            set: { preferences.svgScriptPolicy = $0 ? .isolated : .disabled }
        )
    }

    private var fileSettings: some View {
        Form {
            Section(OneViewL10n.string("settings.section.folder_browsing")) {
                Picker(OneViewL10n.string("settings.folder.neighbors"), selection: $preferences.folderNavigationMode) {
                    Text(OneViewL10n.string("settings.folder.system"))
                        .tag(FolderNavigationMode.systemAssignments)
                    Text(OneViewL10n.string("settings.folder.same_category"))
                        .tag(FolderNavigationMode.sameCategory)
                    Text(OneViewL10n.string("settings.folder.all"))
                        .tag(FolderNavigationMode.allSupported)
                }
                .pickerStyle(.menu)

                Text(folderNavigationExplanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section(OneViewL10n.string("settings.section.default_app")) {
                ForEach(FileCategory.allCases, id: \.self) { category in
                    associationRow(category)
                }

                Text(OneViewL10n.string("settings.default.html_note"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.columns)
        .scenePadding()
    }

    private var folderNavigationExplanation: String {
        switch preferences.folderNavigationMode {
        case .systemAssignments:
            OneViewL10n.string("settings.folder.system_explanation")
        case .sameCategory:
            OneViewL10n.string("settings.folder.same_explanation")
        case .allSupported:
            OneViewL10n.string("settings.folder.all_explanation")
        }
    }

    @ViewBuilder
    private func associationRow(_ category: FileCategory) -> some View {
        let state = associations.categoryStates[category] ?? DefaultApplicationCategoryState()
        VStack(alignment: .leading, spacing: 5) {
            LabeledContent {
                HStack(spacing: 10) {
                    associationStatus(state.coverage)
                    if state.coverage != .selected {
                        Button(OneViewL10n.string(
                            state.coverage.isPartial
                                ? "settings.default.assign_all"
                                : "settings.default.assign"
                        )) {
                            Task {
                                await associations.assign(category)
                                associationsDidChange()
                            }
                        }
                        .disabled(associations.activeCategory != nil)
                    }
                    if state.isAssigning {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(OneViewL10n.string("settings.default.assigning"))
                    }
                }
            } label: {
                Label(category.settingsTitle, systemImage: category.settingsSymbol)
            }

            if let errorMessage = state.errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(OneViewL10n.string("error.prefix", errorMessage))
            }
        }
    }

    private func associationStatus(
        _ coverage: DefaultApplicationAssociationCoverage
    ) -> some View {
        let presentation = coverage.settingsPresentation
        return Label(presentation.title, systemImage: presentation.symbol)
            .font(.callout)
            .foregroundStyle(presentation.color)
            .accessibilityLabel(presentation.accessibilityLabel)
    }
}

private extension DefaultApplicationAssociationCoverage {
    struct SettingsPresentation {
        let title: String
        let symbol: String
        let color: Color
        let accessibilityLabel: String
    }

    var isPartial: Bool {
        if case .partial = self { return true }
        return false
    }

    var settingsPresentation: SettingsPresentation {
        switch self {
        case .checking:
            SettingsPresentation(
                title: OneViewL10n.string("settings.default.checking"),
                symbol: "clock",
                color: .secondary,
                accessibilityLabel: OneViewL10n.string("settings.default.checked")
            )
        case .otherApplication:
            SettingsPresentation(
                title: OneViewL10n.string("settings.default.other"),
                symbol: "circle",
                color: .secondary,
                accessibilityLabel: OneViewL10n.string("settings.default.other_accessibility")
            )
        case let .partial(selected, total):
            SettingsPresentation(
                title: OneViewL10n.string("settings.default.partial"),
                symbol: "circle.lefthalf.filled",
                color: .orange,
                accessibilityLabel: OneViewL10n.string(
                    "settings.default.partial_accessibility",
                    Int64(selected),
                    Int64(total)
                )
            )
        case .selected:
            SettingsPresentation(
                title: OneViewL10n.string("settings.default.assigned"),
                symbol: "checkmark.circle.fill",
                color: .green,
                accessibilityLabel: OneViewL10n.string("settings.default.assigned_accessibility")
            )
        }
    }
}

private extension FileCategory {
    var settingsTitle: String {
        OneViewL10n.string(SupportedFormatsCatalog.displayNameKey(for: self))
    }

    var settingsSymbol: String {
        switch self {
        case .images: "photo"
        case .pdf: "doc.richtext"
        case .video: "film"
        case .text: "curlybraces"
        }
    }
}
