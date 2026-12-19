import SwiftUI
import Observation
import Carbon.HIToolbox

struct SettingsView: View {
    var body: some View {
        TabView {
            AppearanceSettingsTab()
                .tabItem {
                    Label(localized("Appearance"), systemImage: "paintbrush")
                }

            GeneralSettingsTab()
                .tabItem {
                    Label(localized("General"), systemImage: "gearshape")
                }

            ColumnsSettingsTab()
                .tabItem {
                    Label(localized("Columns"), systemImage: "tablecells")
                }

            FileTypesSettingsTab()
                .tabItem {
                    Label(localized("File Types"), systemImage: "doc.badge.gearshape")
                }

            SemanticModelSettingsView()
                .tabItem {
                    Label(localized("AI Models"), systemImage: "brain")
                }

            ShortcutsSettingsTab()
                .tabItem {
                    Label(localized("Shortcuts"), systemImage: "keyboard")
                }
        }
        .frame(width: 520, height: 460)
    }
}

// MARK: - Appearance Settings

struct AppearanceSettingsTab: View {
    @Environment(AppTheme.self) private var theme

    var body: some View {
        @Bindable var theme = theme
        Form {
            Section(localized("Interface Style")) {
                Picker(localized("Style"), selection: $theme.interfaceStyle) {
                    ForEach(InterfaceStyle.allCases) { style in
                        Text(style.label).tag(style)
                    }
                }
                .pickerStyle(.radioGroup)

                Text(theme.isExplorer
                     ? localized("Uses a Windows 11 Explorer-inspired command bar, navigation chrome, sidebar and Details view while preserving native macOS behaviour.")
                     : localized("Uses Seeker’s native macOS visual style and controls."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(localized("Explorer Preview")) {
                HStack(spacing: 10) {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(theme.isExplorer
                            ? Color(red: 0.96, green: 0.72, blue: 0.18)
                            : Color.accentColor)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(localized("Documents"))
                            .font(.system(size: 12, weight: .medium))
                        Text(localized("Date modified    Type    Size"))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(10)
                .background(theme.isExplorer ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: theme.isExplorer ? 4 : 8, style: .continuous))
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - General Settings

@MainActor @Observable
final class VideoSummaryCacheSettingsModel {
    private let cache: VideoSummaryCache
    private(set) var bytes: Int64?
    private(set) var isClearing = false
    private(set) var sizeUnavailable = false
    var errorMessage: String?

    init(cache: VideoSummaryCache = .shared) {
        self.cache = cache
    }

    var directory: URL { cache.directory }

    var sizeLabel: String {
        if let bytes {
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        return sizeUnavailable ? localized("Unavailable") : localized("Calculating…")
    }

    func refresh() async {
        do {
            let size = try await cache.currentSizeBytes()
            try Task.checkCancellation()
            bytes = size
            sizeUnavailable = false
        } catch is CancellationError {
            return
        } catch {
            bytes = nil
            sizeUnavailable = true
            errorMessage = localized("Could not read the video summary cache size: %@", error.localizedDescription)
        }
    }

    func clear() async {
        guard !isClearing else { return }
        isClearing = true
        errorMessage = nil
        defer { isClearing = false }
        do {
            try await cache.clear()
            await refresh()
        } catch {
            let message = localized("Could not clear the video summary cache: %@", error.localizedDescription)
            await refresh()
            errorMessage = message
        }
    }
}

struct GeneralSettingsTab: View {
    @Environment(AppState.self) private var appState
    @State private var rememberLastLocation: Bool = SettingsManager.shared.rememberLastLocation
    @State private var showFileExtensions: Bool = SettingsManager.shared.showFileExtensions
    @State private var rememberViewPerFolder: Bool = SettingsManager.shared.rememberViewPerFolder
    @State private var perFolderCount: Int = DirectoryViewStateStore.shared.count
    @State private var defaultSortOrder: FileExplorerViewModel.SortOrder =
        FileExplorerViewModel.SortOrder(rawValue: SettingsManager.shared.defaultSortOrder) ?? .name
    @State private var defaultSortAscending: Bool = SettingsManager.shared.defaultSortAscending
    @State private var defaultViewMode: FileExplorerViewModel.ViewMode =
        FileExplorerViewModel.ViewMode(rawValue: SettingsManager.shared.defaultViewMode) ?? .list
    @State private var defaultShowHiddenFiles: Bool = SettingsManager.shared.defaultShowHiddenFiles
    @State private var autoPreviewInterval: Double = SettingsManager.shared.autoPreviewInterval
    @State private var textPreviewLimitKB: Double = Double(SettingsManager.shared.textPreviewByteLimit / 1024)
    @State private var thumbnailCacheBytes: Int64?
    @State private var isClearingCache: Bool = false
    @State private var cacheSizeRefreshTask: Task<Void, Never>?
    @State private var videoSummaryCache = VideoSummaryCacheSettingsModel()

    var body: some View {
        Form {
            Section {
                Picker(localized("Language"), selection: Binding(
                    get: { Localization.shared.language },
                    set: { Localization.shared.setLanguage($0) }
                )) {
                    ForEach(AppLanguage.allCases, id: \.self) { language in
                        Text(language.label).tag(language)
                    }
                }
            }

            Section(localized("Navigation")) {
                Toggle(localized("Remember last opened locations"), isOn: $rememberLastLocation)
                    .onChange(of: rememberLastLocation) { _, newValue in
                        SettingsManager.shared.rememberLastLocation = newValue
                    }
                Text(localized("When enabled, Seeker will restore the folder locations of both explorer panels on next launch."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(localized("Folder View Settings")) {
                Toggle(localized("Remember view settings per folder"), isOn: $rememberViewPerFolder)
                    .onChange(of: rememberViewPerFolder) { _, newValue in
                        SettingsManager.shared.rememberViewPerFolder = newValue
                    }
                Picker(localized("Default sort by"), selection: $defaultSortOrder) {
                    ForEach(FileExplorerViewModel.SortOrder.allCases, id: \.self) { order in
                        Text(localized(order.rawValue)).tag(order)
                    }
                }
                .onChange(of: defaultSortOrder) { _, newValue in
                    SettingsManager.shared.defaultSortOrder = newValue.rawValue
                }
                Picker(localized("Default order"), selection: $defaultSortAscending) {
                    Text(localized("Ascending")).tag(true)
                    Text(localized("Descending")).tag(false)
                }
                .onChange(of: defaultSortAscending) { _, newValue in
                    SettingsManager.shared.defaultSortAscending = newValue
                }
                Picker(localized("Default view"), selection: $defaultViewMode) {
                    ForEach(FileExplorerViewModel.ViewMode.allCases, id: \.self) { mode in
                        Text(localized(mode.rawValue)).tag(mode)
                    }
                }
                .onChange(of: defaultViewMode) { _, newValue in
                    SettingsManager.shared.defaultViewMode = newValue.rawValue
                }
                Toggle(localized("Show hidden files by default"), isOn: $defaultShowHiddenFiles)
                    .onChange(of: defaultShowHiddenFiles) { _, newValue in
                        SettingsManager.shared.defaultShowHiddenFiles = newValue
                    }
                HStack {
                    Text(perFolderCount == 0
                         ? localized("No folders customised yet.")
                         : localized(perFolderCount == 1 ? "%@ folder customised." : "%@ folders customised.", perFolderCount))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(localized("Reset All")) {
                        DirectoryViewStateStore.shared.removeAll()
                        perFolderCount = DirectoryViewStateStore.shared.count
                    }
                    .controlSize(.small)
                    .disabled(perFolderCount == 0)
                }
                Text(localized("Folders you customise remember their own sort order, view mode and hidden-file visibility; every other folder uses the defaults above. Settings are stored in a single file under Application Support that you can delete at any time."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(localized("Display")) {
                Toggle(localized("Show file extensions"), isOn: $showFileExtensions)
                    .onChange(of: showFileExtensions) { _, newValue in
                        SettingsManager.shared.showFileExtensions = newValue
                    }
                Text(localized("When disabled, file extensions are hidden (e.g. 'photo' instead of 'photo.jpg')."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(localized("Quick Look")) {
                HStack {
                    Text(localized("Auto Preview interval"))
                    Spacer()
                    TextField(
                        "",
                        value: $autoPreviewInterval,
                        format: .number.precision(.fractionLength(0...3))
                    )
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 70)
                    Text("s")
                        .foregroundStyle(.secondary)
                    Stepper(
                        "",
                        value: $autoPreviewInterval,
                        in: SettingsManager.autoPreviewIntervalMin...SettingsManager.autoPreviewIntervalMax,
                        step: 0.25
                    )
                    .labelsHidden()
                }
                .onChange(of: autoPreviewInterval) { _, newValue in
                    // Clamp to a sane minimum to avoid 0 / negative timers,
                    // but allow any positive value the user wants to type.
                    let clamped = max(SettingsManager.autoPreviewIntervalMin, newValue)
                    if clamped != newValue {
                        autoPreviewInterval = clamped
                    }
                    SettingsManager.shared.autoPreviewInterval = clamped
                }
                Text(localized("Seconds between slides when Auto Preview is running through a folder or a multi-selection of files. Type any value (minimum %@s).", String(format: "%.2f", SettingsManager.autoPreviewIntervalMin)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(localized("Text Preview")) {
                HStack {
                    Text(localized("Read limit"))
                    Spacer()
                    TextField(
                        "",
                        value: $textPreviewLimitKB,
                        format: .number.precision(.fractionLength(0))
                    )
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 80)
                    Text("KB")
                        .foregroundStyle(.secondary)
                    Stepper(
                        "",
                        value: $textPreviewLimitKB,
                        in: Double(SettingsManager.textPreviewByteLimitMin / 1024)...Double(SettingsManager.textPreviewByteLimitMax / 1024),
                        step: 64
                    )
                    .labelsHidden()
                }
                .onChange(of: textPreviewLimitKB) { _, newValue in
                    let minKB = Double(SettingsManager.textPreviewByteLimitMin / 1024)
                    let maxKB = Double(SettingsManager.textPreviewByteLimitMax / 1024)
                    let clamped = min(max(newValue, minKB), maxKB)
                    if clamped != newValue {
                        textPreviewLimitKB = clamped
                    }
                    SettingsManager.shared.textPreviewByteLimit = Int(clamped) * 1024
                }
                Text(localized("Press [ or ] to open the plain-text preview for any file. Only the first %@ KB are read so large files open instantly. While the window is open, use the arrow keys to browse files.", Int(textPreviewLimitKB)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(localized("Caches")) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(localized("Thumbnail Cache"))
                        Text(thumbnailCacheSizeLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(localized("Reveal in Seeker")) {
                        let cacheURL = DiskThumbnailCache.shared.directoryURL
                        appState.activeExplorer.revealAndSelect(cacheURL)
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    .controlSize(.small)
                    Button(isClearingCache ? localized("Clearing…") : localized("Clear Cache")) {
                        clearThumbnailCache()
                    }
                    .controlSize(.small)
                    .disabled(isClearingCache)
                }
                Text(localized("Image, PDF and video previews shown in icon view are cached on disk so they don't have to be regenerated on every launch. Clearing this is safe; previews will be re-rendered on demand."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(localized("Video Summary Cache"))
                        Text(videoSummaryCache.sizeLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(localized("Reveal in Seeker")) {
                        appState.activeExplorer.revealAndSelect(videoSummaryCache.directory)
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    .controlSize(.small)
                    Button(videoSummaryCache.isClearing ? localized("Clearing…") : localized("Clear Cache")) {
                        Task { await videoSummaryCache.clear() }
                    }
                    .controlSize(.small)
                    .disabled(videoSummaryCache.isClearing || videoSummaryCache.bytes == 0)
                    .accessibilityLabel(localized("Clear Video Summary Cache"))
                }
                Text(localized("Deletes cached video summary frames only, not source videos, exported PNGs or icon-view thumbnails. Open summaries remain visible; new generations can cache frames again."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task {
            await refreshThumbnailCacheSize()
        }
        .task {
            await videoSummaryCache.refresh()
        }
        .alert(localized("Video Summary Cache Error"), isPresented: Binding(
            get: { videoSummaryCache.errorMessage != nil },
            set: { if !$0 { videoSummaryCache.errorMessage = nil } }
        )) {
            Button(localized("OK")) { videoSummaryCache.errorMessage = nil }
        } message: {
            Text(videoSummaryCache.errorMessage ?? "")
        }
        .onDisappear {
            cacheSizeRefreshTask?.cancel()
        }
    }

    private var thumbnailCacheSizeLabel: String {
        if let bytes = thumbnailCacheBytes {
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        return localized("Calculating…")
    }

    private func refreshThumbnailCacheSize() async {
        let bytes = await DiskThumbnailCache.shared.currentSizeBytes()
        await MainActor.run { thumbnailCacheBytes = bytes }
    }

    private func clearThumbnailCache() {
        guard !isClearingCache else { return }
        isClearingCache = true
        cacheSizeRefreshTask?.cancel()
        cacheSizeRefreshTask = Task {
            await DiskThumbnailCache.shared.clearAndWait()
            await MainActor.run {
                ThumbnailCache.clearMemory()
            }
            await refreshThumbnailCacheSize()
            await MainActor.run { isClearingCache = false }
        }
    }
}

// MARK: - Columns Settings

struct ColumnsSettingsTab: View {
    @State private var columns: [ColumnID] = SettingsManager.shared.columnOrder
    @State private var columnVisibility: [ColumnID: Bool] = {
        var vis: [ColumnID: Bool] = [:]
        for col in ColumnID.allCases {
            vis[col] = SettingsManager.shared.isColumnVisible(col)
        }
        return vis
    }()

    var body: some View {
        Form {
            Section(localized("List View Columns")) {
                HStack {
                    Toggle("", isOn: .constant(true))
                        .labelsHidden()
                        .disabled(true)
                    Text(localized("Name"))
                    Spacer()
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                ForEach(Array(columns.enumerated()), id: \.element) { index, col in
                    HStack {
                        Toggle("", isOn: Binding(
                            get: { columnVisibility[col] ?? true },
                            set: { newValue in
                                columnVisibility[col] = newValue
                                SettingsManager.shared.setColumnVisible(col, newValue)
                                NotificationCenter.default.post(name: .columnSettingsChanged, object: nil)
                            }
                        ))
                        .labelsHidden()
                        Text(col.label)
                        Spacer()
                        Button {
                            guard index > 0 else { return }
                            columns.swapAt(index, index - 1)
                            SettingsManager.shared.columnOrder = columns
                            NotificationCenter.default.post(name: .columnSettingsChanged, object: nil)
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderless)
                        .disabled(index == 0)

                        Button {
                            guard index < columns.count - 1 else { return }
                            columns.swapAt(index, index + 1)
                            SettingsManager.shared.columnOrder = columns
                            NotificationCenter.default.post(name: .columnSettingsChanged, object: nil)
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderless)
                        .disabled(index == columns.count - 1)
                    }
                }

                Text(localized("Use arrows to reorder columns. Name is always first."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - File Types Settings

/// Lets the user review and remove the per-extension "Always Open With"
/// mappings configured from the file context menu, and add new ones.
struct FileTypesSettingsTab: View {
    @State private var mappings: [Mapping] = FileTypesSettingsTab.loadMappings()
    @State private var defaultAppError: String?

    private struct Mapping: Identifiable {
        var id: String { ext }
        let ext: String
        let appPath: String
        var appName: String { FileManager.default.displayName(atPath: appPath) }
        var appExists: Bool { FileManager.default.fileExists(atPath: appPath) }
    }

    var body: some View {
        Form {
            Section(localized("Always Open With")) {
                if mappings.isEmpty {
                    Text(localized("No file types configured. Right-click a file and choose “Always Open With” to set a default app for that file type."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(mappings, id: \.ext) { mapping in
                        HStack(spacing: 10) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: mapping.appPath))
                                .resizable()
                                .frame(width: 18, height: 18)
                            Text(".\(mapping.ext)")
                                .font(.system(.body, design: .monospaced))
                                .frame(width: 70, alignment: .leading)
                            Text(mapping.appName)
                                .foregroundStyle(mapping.appExists ? Color.primary : Color.red)
                            Spacer()
                            Button {
                                changeApp(for: mapping.ext)
                            } label: {
                                Image(systemName: "pencil")
                            }
                            .buttonStyle(.borderless)
                            .help(localized("Change app"))
                            Button {
                                updateDefaultApp(nil, for: mapping.ext)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help(localized("Restore previous system default"))
                        }
                    }
                }

                Text(localized("New choices change the macOS default application, including Finder. Extensions sharing a file type change together. Remove restores the previous default unless it has since been changed outside Seeker. Old Seeker-only choices must be selected again to apply system-wide."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { reload() }
        .alert(localized("Default Application Error"), isPresented: Binding(
            get: { defaultAppError != nil },
            set: { if !$0 { defaultAppError = nil } }
        )) {
            Button(localized("OK")) { defaultAppError = nil }
        } message: {
            Text(defaultAppError ?? "")
        }
    }

    private func changeApp(for ext: String) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let appURL = panel.url {
            updateDefaultApp(appURL, for: ext)
        }
    }

    private func updateDefaultApp(_ appURL: URL?, for ext: String) {
        Task { @MainActor in
            do {
                try await SettingsManager.shared.setDefaultApp(appURL, forExtension: ext)
                reload()
            } catch {
                defaultAppError = error.localizedDescription
            }
        }
    }

    private func reload() {
        mappings = Self.loadMappings()
    }

    private static func loadMappings() -> [Mapping] {
        SettingsManager.shared.defaultAppPathsByExtension
            .map { Mapping(ext: $0.key, appPath: $0.value) }
            .sorted { $0.ext < $1.ext }
    }
}

// MARK: - Shortcuts Settings

struct ShortcutsSettingsTab: View {    @State private var shortcuts: [ShortcutAction: KeyShortcut] = {
        var map: [ShortcutAction: KeyShortcut] = [:]
        for action in ShortcutAction.allCases {
            map[action] = SettingsManager.shared.shortcut(for: action)
        }
        return map
    }()
    @State private var searchText = ""
    @State private var recordingAction: ShortcutAction?
    @State private var conflictAlert = false
    @State private var conflictMessage = ""

    private var filteredActions: [ShortcutAction] {
        if searchText.isEmpty { return ShortcutAction.allCases }
        return ShortcutAction.allCases.filter {
            $0.label.localizedCaseInsensitiveContains(searchText)
        }
    }

    private static var reservedShortcuts: [(shortcut: KeyShortcut, label: String)] { [
        (KeyShortcut(key: ",", modifiers: [.command]), localized("Settings")),
        (KeyShortcut(key: "q", modifiers: [.command]), localized("Quit")),
        (KeyShortcut(key: "h", modifiers: [.command]), localized("Hide App")),
        (KeyShortcut(key: "h", modifiers: [.command, .option]), localized("Hide Others")),
        (KeyShortcut(key: "m", modifiers: [.command]), localized("Minimize")),
        (KeyShortcut(key: "c", modifiers: [.command]), localized("Copy")),
        (KeyShortcut(key: "v", modifiers: [.command]), localized("Paste")),
        (KeyShortcut(key: "x", modifiers: [.command]), localized("Cut")),
        (KeyShortcut(key: "a", modifiers: [.command]), localized("Select All")),
        (KeyShortcut(key: "z", modifiers: [.command]), localized("Undo")),
        (KeyShortcut(key: "z", modifiers: [.command, .shift]), localized("Redo")),
        (KeyShortcut(key: "n", modifiers: [.command]), localized("New Window")),
        (KeyShortcut(key: "f", modifiers: [.command]), localized("Find")),
        (KeyShortcut(key: "p", modifiers: [.command]), localized("Print")),
        (KeyShortcut(key: "r", modifiers: [.command]), localized("Refresh")),
    ] }

    var body: some View {
        VStack(spacing: 0) {
            // Search bar
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                TextField(localized("Search shortcuts…"), text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 8)

            // Shortcuts list
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(ShortcutCategory.allCases, id: \.self) { category in
                        let actions = filteredActions.filter { $0.category == category }
                        if !actions.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(localized(category.rawValue).uppercased())
                                    .font(.system(size: 9, weight: .bold, design: .rounded))
                                    .foregroundColor(.secondary.opacity(0.6))
                                    .tracking(0.5)
                                    .padding(.horizontal, 4)
                                    .padding(.bottom, 4)

                                ForEach(actions) { action in
                                    ShortcutRow(
                                        action: action,
                                        shortcut: shortcuts[action] ?? action.defaultShortcut,
                                        isRecording: recordingAction == action,
                                        onStartRecording: { recordingAction = action },
                                        onRecord: { newShortcut in
                                            // Check for reserved system/menu shortcuts
                                            if let reserved = Self.reservedShortcuts.first(where: { $0.shortcut == newShortcut }) {
                                                recordingAction = nil
                                                ShortcutRecorderNSView.isRecordingShortcut = false
                                                ShortcutRecorderNSView.activeRecorder = nil
                                                conflictMessage = localized("\"%@\" is reserved by the system for \"%@\". Choose a different shortcut.", newShortcut.displayString, reserved.label)
                                                conflictAlert = true
                                                return
                                            }
                                            // Check for conflicts with other configured shortcuts
                                            if let conflict = shortcuts.first(where: { $0.key != action && $0.value == newShortcut }) {
                                                recordingAction = nil
                                                ShortcutRecorderNSView.isRecordingShortcut = false
                                                ShortcutRecorderNSView.activeRecorder = nil
                                                conflictMessage = localized("\"%@\" is already used by \"%@\". Choose a different shortcut.", newShortcut.displayString, conflict.key.label)
                                                conflictAlert = true
                                                return
                                            }
                                            shortcuts[action] = newShortcut
                                            SettingsManager.shared.setShortcut(newShortcut, for: action)
                                            recordingAction = nil
                                            ShortcutRecorderNSView.isRecordingShortcut = false
                                            ShortcutRecorderNSView.activeRecorder = nil
                                        },
                                        onCancel: {
                                            recordingAction = nil
                                            ShortcutRecorderNSView.isRecordingShortcut = false
                                            ShortcutRecorderNSView.activeRecorder = nil
                                        },
                                        onReset: {
                                            shortcuts[action] = action.defaultShortcut
                                            SettingsManager.shared.resetShortcut(for: action)
                                            recordingAction = nil
                                            ShortcutRecorderNSView.isRecordingShortcut = false
                                            ShortcutRecorderNSView.activeRecorder = nil
                                        }
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }

            Divider()

            // Footer
            HStack {
                Button(localized("Reset All to Defaults")) {
                    SettingsManager.shared.resetAllShortcuts()
                    for action in ShortcutAction.allCases {
                        shortcuts[action] = action.defaultShortcut
                    }
                    recordingAction = nil
                }
                .font(.system(size: 11))
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .alert(localized("Shortcut Conflict"), isPresented: $conflictAlert) {
            Button(localized("OK"), role: .cancel) { }
        } message: {
            Text(conflictMessage)
        }
    }
}

// MARK: - Shortcut Row

struct ShortcutRow: View {
    let action: ShortcutAction
    let shortcut: KeyShortcut
    let isRecording: Bool
    let onStartRecording: () -> Void
    let onRecord: (KeyShortcut) -> Void
    let onCancel: () -> Void
    let onReset: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack {
            Text(action.label)
                .font(.system(size: 12))
                .frame(maxWidth: .infinity, alignment: .leading)

            if isRecording {
                ShortcutRecorderField(onRecord: onRecord, onCancel: onCancel)
                    .frame(width: 160)
            } else {
                Button(action: onStartRecording) {
                    Text(shortcut.displayString)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .frame(minWidth: 60)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(hovering ? Color.primary.opacity(0.08) : Color.primary.opacity(0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }

                if shortcut != action.defaultShortcut {
                    Button(action: onReset) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 9))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(localized("Reset to default"))
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
    }
}

// MARK: - Shortcut Recorder

struct ShortcutRecorderField: NSViewRepresentable {
    let onRecord: (KeyShortcut) -> Void
    let onCancel: () -> Void

    func makeNSView(context: Context) -> ShortcutRecorderNSView {
        let view = ShortcutRecorderNSView()
        view.onRecord = onRecord
        view.onCancel = onCancel
        DispatchQueue.main.async {
            view.window?.makeFirstResponder(view)
        }
        return view
    }

    func updateNSView(_ nsView: ShortcutRecorderNSView, context: Context) {
        nsView.onRecord = onRecord
        nsView.onCancel = onCancel
    }
}

class ShortcutRecorderNSView: NSView {
    static var isRecordingShortcut = false
    static weak var activeRecorder: ShortcutRecorderNSView?
    var onRecord: ((KeyShortcut) -> Void)?
    var onCancel: (() -> Void)?

    private let label: NSTextField = {
        let tf = NSTextField(labelWithString: localized("Type shortcut…"))
        tf.font = .systemFont(ofSize: 11, weight: .medium)
        tf.textColor = .secondaryLabelColor
        tf.alignment = .center
        return tf
    }()

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        ShortcutRecorderNSView.isRecordingShortcut = true
        ShortcutRecorderNSView.activeRecorder = self
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        ShortcutRecorderNSView.isRecordingShortcut = false
        ShortcutRecorderNSView.activeRecorder = nil
        return super.resignFirstResponder()
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.borderWidth = 1.5
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
        addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 160, height: 24)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onCancel?()
            return
        }

        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Require at least Cmd or Ctrl for non-special keys
        let key = keyString(from: event)
        guard !key.isEmpty else { return }

        var mods: Set<KeyShortcut.KeyModifier> = []
        if modifiers.contains(.command) { mods.insert(.command) }
        if modifiers.contains(.shift) { mods.insert(.shift) }
        if modifiers.contains(.option) { mods.insert(.option) }
        if modifiers.contains(.control) { mods.insert(.control) }

        let shortcut = KeyShortcut(key: key, modifiers: mods)
        onRecord?(shortcut)
    }

    private func keyString(from event: NSEvent) -> String {
        switch Int(event.keyCode) {
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Return: return "⏎"
        case kVK_Tab: return "⇥"
        case kVK_Space: return "Space"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_Home: return "Home"
        case kVK_End: return "End"
        case kVK_PageUp: return "PgUp"
        case kVK_PageDown: return "PgDn"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        default:
            return event.charactersIgnoringModifiers?.lowercased() ?? ""
        }
    }
}
