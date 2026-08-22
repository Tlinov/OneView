import SwiftUI

enum OneViewSettingsTab: Hashable {
    case viewing
    case files
}

struct OneViewSettingsView: View {
    static let contentSize = CGSize(width: 580, height: 430)

    @Bindable var preferences: OneViewPreferences
    @Bindable var associations: DefaultApplicationAssociationService
    let associationsDidChange: () -> Void

    @State private var showsResetConfirmation = false
    @State private var selectedTab: OneViewSettingsTab

    init(
        preferences: OneViewPreferences,
        associations: DefaultApplicationAssociationService,
        initialTab: OneViewSettingsTab = .viewing,
        associationsDidChange: @escaping () -> Void
    ) {
        self.preferences = preferences
        self.associations = associations
        self.associationsDidChange = associationsDidChange
        _selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("Просмотр", systemImage: "play.rectangle", value: .viewing) {
                viewingSettings
            }
            Tab("Файлы", systemImage: "folder", value: .files) {
                fileSettings
            }
        }
        .frame(width: Self.contentSize.width, height: Self.contentSize.height)
        .alert("Вернуть исходные настройки?", isPresented: $showsResetConfirmation) {
            Button("Сбросить", role: .destructive) {
                preferences.resetBehavior()
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Системные назначения приложений сохранятся.")
        }
    }

    private var viewingSettings: some View {
        Form {
            Section("Окно") {
                Toggle(
                    "Подгонять окно при смене файла",
                    isOn: fitsWindowOnFileChange
                )
            }

            Section("Масштаб") {
                Picker("При увеличении", selection: $preferences.zoomBehavior) {
                    Text("Окно, затем холст").tag(ViewerZoomBehavior.windowThenCanvas)
                    Text("Только холст").tag(ViewerZoomBehavior.canvasOnly)
                }
                .pickerStyle(.menu)
            }

            Section("Воспроизведение") {
                Toggle(
                    "Запускать анимации автоматически",
                    isOn: $preferences.autoplayAnimations
                )
                Toggle(
                    "Запускать видео автоматически",
                    isOn: $preferences.autoplayVideos
                )
            }

            Section("Жесты") {
                Toggle(
                    "Одиночный щелчок скрывает интерфейс",
                    isOn: $preferences.singleClickTogglesChrome
                )
                Toggle(
                    "Горизонтальный свайп листает файлы",
                    isOn: $preferences.horizontalSwipeNavigation
                )
                Toggle(
                    "Вертикальный свайп листает страницы",
                    isOn: $preferences.verticalPageSwipeNavigation
                )
            }

            Section {
                Button("Вернуть исходные настройки…") {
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

    private var fileSettings: some View {
        Form {
            Section("Листание папки") {
                Picker("Соседние файлы", selection: $preferences.folderNavigationMode) {
                    Text("По назначениям macOS").tag(FolderNavigationMode.systemAssignments)
                    Text("Только такой же тип").tag(FolderNavigationMode.sameCategory)
                    Text("Все поддерживаемые").tag(FolderNavigationMode.allSupported)
                }
                .pickerStyle(.menu)

                Text(folderNavigationExplanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Приложение по умолчанию") {
                ForEach(FileCategory.allCases, id: \.self) { category in
                    associationRow(category)
                }

                Text("HTML открывается явно и остаётся за выбранным браузером.")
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
            "Тип открытого файла листается всегда. Остальные входят, когда OneView назначен для них в macOS."
        case .sameCategory:
            "Изображения листаются с изображениями, видео — с видео, текст — с текстом."
        case .allSupported:
            "Листание включает изображения, PDF, видео и текстовые документы одной папки."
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
                        Button(state.coverage.isPartial ? "Назначить всё" : "Назначить") {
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
                            .accessibilityLabel("Назначение выполняется")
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
                    .accessibilityLabel("Ошибка: \(errorMessage)")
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
                title: "Проверяем…",
                symbol: "clock",
                color: .secondary,
                accessibilityLabel: "Проверяется"
            )
        case .otherApplication:
            SettingsPresentation(
                title: "Другое приложение",
                symbol: "circle",
                color: .secondary,
                accessibilityLabel: "Выбрано другое приложение"
            )
        case let .partial(selected, total):
            SettingsPresentation(
                title: "Частично",
                symbol: "circle.lefthalf.filled",
                color: .orange,
                accessibilityLabel: "OneView назначен для \(selected) из \(total) форматов"
            )
        case .selected:
            SettingsPresentation(
                title: "Назначено",
                symbol: "checkmark.circle.fill",
                color: .green,
                accessibilityLabel: "OneView назначен"
            )
        }
    }
}

private extension FileCategory {
    var settingsTitle: String {
        switch self {
        case .images: "Изображения"
        case .pdf: "PDF"
        case .video: "Видео"
        case .text: "Текст и код"
        }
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
