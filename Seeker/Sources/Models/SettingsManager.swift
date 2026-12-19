import Foundation
import CoreGraphics
import Carbon.HIToolbox
import AppKit
import UniformTypeIdentifiers

enum InterfaceStyle: String, CaseIterable, Identifiable {
    case macOS
    case windowsExplorer

    var id: String { rawValue }

    var label: String {
        switch self {
        case .macOS: return "macOS"
        case .windowsExplorer: return localized("Windows Explorer")
        }
    }
}

enum ColumnID: String, CaseIterable, Identifiable {
    case size = "size"
    case modified = "modified"
    case kind = "kind"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .size: return localized("Size")
        case .modified: return localized("Date Modified")
        case .kind: return localized("Kind")
        }
    }
}

// MARK: - Keyboard Shortcut Configuration

enum ShortcutAction: String, CaseIterable, Identifiable {
    // File operations
    case openFile = "openFile"
    case newFolder = "newFolder"
    case newFile = "newFile"
    case moveToTrash = "moveToTrash"
    case rename = "rename"
    case copyToOtherPane = "copyToOtherPane"
    case moveToOtherPane = "moveToOtherPane"

    // Navigation
    case goBack = "goBack"
    case goForward = "goForward"
    case enclosingFolder = "enclosingFolder"
    case goHome = "goHome"
    case goDesktop = "goDesktop"
    case goDownloads = "goDownloads"
    case goToFolder = "goToFolder"

    // View
    case toggleFavorites = "toggleFavorites"
    case toggleDualPane = "toggleDualPane"
    case listView = "listView"
    case iconView = "iconView"
    case columnView = "columnView"
    case toggleHiddenFiles = "toggleHiddenFiles"

    // Tabs
    case newTab = "newTab"
    case closeTab = "closeTab"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .openFile: return localized("Open File")
        case .newFolder: return localized("New Folder")
        case .newFile: return localized("New File")
        case .moveToTrash: return localized("Move to Trash")
        case .rename: return localized("Rename")
        case .copyToOtherPane: return localized("Copy to Other Pane")
        case .moveToOtherPane: return localized("Move to Other Pane")
        case .goBack: return localized("Back")
        case .goForward: return localized("Forward")
        case .enclosingFolder: return localized("Enclosing Folder")
        case .goHome: return localized("Home")
        case .goDesktop: return localized("Desktop")
        case .goDownloads: return localized("Downloads")
        case .goToFolder: return localized("Go to Folder…")
        case .toggleFavorites: return localized("Toggle Favorites")
        case .toggleDualPane: return localized("Toggle Dual Pane")
        case .listView: return localized("List View")
        case .iconView: return localized("Icon View")
        case .columnView: return localized("Column View")
        case .toggleHiddenFiles: return localized("Show/Hide Hidden Files")
        case .newTab: return localized("New Tab")
        case .closeTab: return localized("Close Tab")
        }
    }

    var category: ShortcutCategory {
        switch self {
        case .openFile, .newFolder, .newFile, .moveToTrash, .rename, .copyToOtherPane, .moveToOtherPane:
            return .fileOperations
        case .goBack, .goForward, .enclosingFolder, .goHome, .goDesktop, .goDownloads, .goToFolder:
            return .navigation
        case .toggleFavorites, .toggleDualPane, .listView, .iconView, .columnView, .toggleHiddenFiles:
            return .view
        case .newTab, .closeTab:
            return .tabs
        }
    }

    var defaultShortcut: KeyShortcut {
        switch self {
        case .openFile: return KeyShortcut(key: "o", modifiers: [.command])
        case .newFolder: return KeyShortcut(key: "n", modifiers: [.command, .shift])
        case .newFile: return KeyShortcut(key: "n", modifiers: [.command, .option])
        case .moveToTrash: return KeyShortcut(key: "⌫", modifiers: [.command])
        case .rename: return KeyShortcut(key: "⏎", modifiers: [])
        case .copyToOtherPane: return KeyShortcut(key: "c", modifiers: [.command, .shift])
        case .moveToOtherPane: return KeyShortcut(key: "m", modifiers: [.command, .shift])
        case .goBack: return KeyShortcut(key: "[", modifiers: [.command])
        case .goForward: return KeyShortcut(key: "]", modifiers: [.command])
        case .enclosingFolder: return KeyShortcut(key: "↑", modifiers: [.command])
        case .goHome: return KeyShortcut(key: "h", modifiers: [.command, .shift])
        case .goDesktop: return KeyShortcut(key: "d", modifiers: [.command, .shift])
        case .goDownloads: return KeyShortcut(key: "l", modifiers: [.command, .shift])
        case .goToFolder: return KeyShortcut(key: "g", modifiers: [.command, .shift])
        case .toggleFavorites: return KeyShortcut(key: "b", modifiers: [.command])
        case .toggleDualPane: return KeyShortcut(key: "u", modifiers: [.command])
        case .listView: return KeyShortcut(key: "1", modifiers: [.command])
        case .iconView: return KeyShortcut(key: "2", modifiers: [.command])
        case .columnView: return KeyShortcut(key: "3", modifiers: [.command])
        case .toggleHiddenFiles: return KeyShortcut(key: ".", modifiers: [.command, .shift])
        case .newTab: return KeyShortcut(key: "t", modifiers: [.command])
        case .closeTab: return KeyShortcut(key: "w", modifiers: [.command])
        }
    }
}

enum ShortcutCategory: String, CaseIterable {
    case fileOperations = "File Operations"
    case navigation = "Navigation"
    case view = "View"
    case tabs = "Tabs"
}

struct KeyShortcut: Codable, Hashable {
    var key: String
    var modifiers: Set<KeyModifier>

    enum KeyModifier: String, Codable, CaseIterable, Hashable {
        case command
        case shift
        case option
        case control
    }

    var displayString: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("⌃") }
        if modifiers.contains(.option) { parts.append("⌥") }
        if modifiers.contains(.shift) { parts.append("⇧") }
        if modifiers.contains(.command) { parts.append("⌘") }
        parts.append(keyDisplayString)
        return parts.joined()
    }

    private var keyDisplayString: String {
        switch key.lowercased() {
        case "⌫", "delete": return "⌫"
        case "⏎", "return": return "⏎"
        case "↑", "uparrow": return "↑"
        case "↓", "downarrow": return "↓"
        case "←", "leftarrow": return "←"
        case "→", "rightarrow": return "→"
        case " ", "space": return localized("Space")
        case "⇥", "tab": return "⇥"
        case "⎋", "escape": return "⎋"
        default: return key.uppercased()
        }
    }
}

@MainActor
final class SettingsManager {
    static let shared = SettingsManager()

    private let defaults: UserDefaults
    private let applicationForType: (UTType) -> URL?
    private let setApplicationForType: (URL, UTType) async throws -> Void
    private var changingDefaultApplication = false

    init(
        defaults: UserDefaults = .standard,
        applicationForType: @escaping (UTType) -> URL? = {
            NSWorkspace.shared.urlForApplication(toOpen: $0)
        },
        setApplicationForType: @escaping (URL, UTType) async throws -> Void = {
            try await NSWorkspace.shared.setDefaultApplication(at: $0, toOpen: $1)
        }
    ) {
        self.defaults = defaults
        self.applicationForType = applicationForType
        self.setApplicationForType = setApplicationForType
    }

    private enum Keys {
        static let rememberLastLocation = "rememberLastLocation"
        static let leftPanePath = "lastLeftPanePath"
        static let rightPanePath = "lastRightPanePath"
        static let showFavorites = "showFavorites"
        static let showInfoPanel = "showInfoPanel"
        static let showDualPane = "showDualPane"
        static let showSizeColumn = "showSizeColumn"
        static let showModifiedColumn = "showModifiedColumn"
        static let showKindColumn = "showKindColumn"
        static let columnOrder = "columnOrder"
        static let showFileExtensions = "showFileExtensions"
        static let leftPaneViewMode = "lastLeftPaneViewMode"
        static let rightPaneViewMode = "lastRightPaneViewMode"
        static let iconSize = "iconSize"
        static let userFavorites = "userFavoritePaths"
        static let autoPreviewInterval = "autoPreviewInterval"
        static let textPreviewByteLimit = "textPreviewByteLimit"
        static let defaultAppsByExtension = "defaultAppsByExtension"
        static let systemDefaultApps = "systemDefaultApps"
        static let rememberViewPerFolder = "rememberViewPerFolder"
        static let defaultSortOrder = "defaultSortOrder"
        static let defaultSortAscending = "defaultSortAscending"
        static let defaultViewMode = "defaultViewMode"
        static let defaultShowHiddenFiles = "defaultShowHiddenFiles"
        static let semanticModelID = "semanticModelID"
        static let semanticSearchModelID = "semanticSearchModelID"
        static let imageComparisonModelID = "imageComparisonModelID"
        static let semanticDownloadSource = "semanticDownloadSource"
        static let semanticCustomDownloadURL = "semanticCustomDownloadURL"
        static let useSemanticImageComparison = "useSemanticImageComparison"
        static let semanticModelStoragePath = SemanticModelStorage.settingsKey
        static let semanticSearchSubfolders = "semanticSearchSubfolders"
        static let semanticSearchOCR = "semanticSearchOCR"
        static let semanticSearchMinimumRelevance = "semanticSearchMinimumRelevance"
        static let semanticSearchResultLimit = "semanticSearchResultLimit"
        static let interfaceStyle = "interfaceStyle"
    }
    /// Icon-grid icon edge length in points. Clamped to [iconSizeMin,
    /// iconSizeMax] on read so a corrupted/legacy value can't escape the
    /// supported range. Upper bound matches Finder's icon-view slider.
    static let iconSizeMin: CGFloat = 16
    static let iconSizeMax: CGFloat = 512
    static let iconSizeDefault: CGFloat = 64

    var iconSize: CGFloat {
        get {
            let raw = defaults.object(forKey: Keys.iconSize) as? Double
            let value = CGFloat(raw ?? Double(Self.iconSizeDefault))
            return min(max(value, Self.iconSizeMin), Self.iconSizeMax)
        }
        set {
            let clamped = min(max(newValue, Self.iconSizeMin), Self.iconSizeMax)
            defaults.set(Double(clamped), forKey: Keys.iconSize)
        }
    }

    // MARK: - Auto Preview

    /// Default interval (in seconds) between automatic Quick Look slide
    /// advances. Matches a comfortable "slideshow" cadence; user-overridable.
    static let autoPreviewIntervalDefault: TimeInterval = 1.7
    static let autoPreviewIntervalMin: TimeInterval = 0.25
    static let autoPreviewIntervalMax: TimeInterval = 60

    var autoPreviewInterval: TimeInterval {
        get {
            let raw = defaults.object(forKey: Keys.autoPreviewInterval) as? Double
            let value = raw ?? Self.autoPreviewIntervalDefault
            return min(max(value, Self.autoPreviewIntervalMin), Self.autoPreviewIntervalMax)
        }
        set {
            let clamped = min(max(newValue, Self.autoPreviewIntervalMin), Self.autoPreviewIntervalMax)
            defaults.set(clamped, forKey: Keys.autoPreviewInterval)
        }
    }

    // MARK: - Text Preview

    /// Maximum number of bytes read from a file when showing the plain-text
    /// preview (`[` / `]`). Files larger than this are truncated so opening
    /// a huge file stays instant. Stored in bytes; UI edits it in KB.
    static let textPreviewByteLimitDefault: Int = 128 * 1024      // 128 KB
    static let textPreviewByteLimitMin: Int = 1 * 1024            // 1 KB
    static let textPreviewByteLimitMax: Int = 16 * 1024 * 1024    // 16 MB

    var textPreviewByteLimit: Int {
        get {
            let raw = defaults.object(forKey: Keys.textPreviewByteLimit) as? Int
            let value = raw ?? Self.textPreviewByteLimitDefault
            return min(max(value, Self.textPreviewByteLimitMin), Self.textPreviewByteLimitMax)
        }
        set {
            let clamped = min(max(newValue, Self.textPreviewByteLimitMin), Self.textPreviewByteLimitMax)
            defaults.set(clamped, forKey: Keys.textPreviewByteLimit)
        }
    }

    // MARK: - Semantic Models

    var semanticModelID: String {
        get { defaults.string(forKey: Keys.semanticModelID) ?? SemanticModelDescriptor.defaultModel.id }
        set { defaults.set(newValue, forKey: Keys.semanticModelID) }
    }

    var semanticSearchModelID: String {
        get {
            defaults.string(forKey: Keys.semanticSearchModelID)
                ?? SemanticModelDescriptor.defaultSearchModel.id
        }
        set { defaults.set(newValue, forKey: Keys.semanticSearchModelID) }
    }

    var imageComparisonModelID: String {
        get {
            defaults.string(forKey: Keys.imageComparisonModelID)
                ?? SemanticModelDescriptor.defaultComparisonModel.id
        }
        set { defaults.set(newValue, forKey: Keys.imageComparisonModelID) }
    }

    var semanticDownloadSource: SemanticModelDownloadSource {
        get {
            guard let raw = defaults.string(forKey: Keys.semanticDownloadSource),
                  let source = SemanticModelDownloadSource(rawValue: raw) else { return .modelScope }
            return source
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.semanticDownloadSource) }
    }

    var semanticCustomDownloadURL: String {
        get { defaults.string(forKey: Keys.semanticCustomDownloadURL) ?? "" }
        set { defaults.set(newValue, forKey: Keys.semanticCustomDownloadURL) }
    }

    var useSemanticImageComparison: Bool {
        get { defaults.object(forKey: Keys.useSemanticImageComparison) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Keys.useSemanticImageComparison) }
    }

    var semanticModelStoragePath: String {
        get { defaults.string(forKey: Keys.semanticModelStoragePath) ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                defaults.removeObject(forKey: Keys.semanticModelStoragePath)
            } else {
                defaults.set(trimmed, forKey: Keys.semanticModelStoragePath)
            }
        }
    }

    var semanticSearchSubfolders: Bool {
        get { defaults.object(forKey: Keys.semanticSearchSubfolders) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Keys.semanticSearchSubfolders) }
    }

    var semanticSearchOCR: Bool {
        get { defaults.object(forKey: Keys.semanticSearchOCR) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.semanticSearchOCR) }
    }

    var semanticSearchMinimumRelevance: Double {
        get {
            let value = defaults.object(forKey: Keys.semanticSearchMinimumRelevance) as? Double ?? 0.65
            return min(max(value, 0.25), 0.95)
        }
        set { defaults.set(min(max(newValue, 0.25), 0.95), forKey: Keys.semanticSearchMinimumRelevance) }
    }

    var semanticSearchResultLimit: Int {
        get {
            let value = defaults.object(forKey: Keys.semanticSearchResultLimit) as? Int ?? 50
            return [10, 25, 50, 100].contains(value) ? value : 50
        }
        set { defaults.set([10, 25, 50, 100].contains(newValue) ? newValue : 50, forKey: Keys.semanticSearchResultLimit) }
    }

    // MARK: - Default "Always Open With" Apps

    /// History of choices made in Seeker. The current handler is read from
    /// macOS so changes made in Finder are respected too.
    var defaultAppPathsByExtension: [String: String] {
        get { defaults.dictionary(forKey: Keys.defaultAppsByExtension) as? [String: String] ?? [:] }
        set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: Keys.defaultAppsByExtension)
            } else {
                defaults.set(newValue, forKey: Keys.defaultAppsByExtension)
            }
        }
    }

    /// Returns the current system handler, not a potentially stale local choice.
    func defaultApp(forExtension ext: String) -> URL? {
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext.lowercased()) else { return nil }
        return applicationForType(type)
    }

    private struct SystemDefaultApp: Codable {
        let originalAppPath: String?
        var appPath: String
        var extensions: [String]
    }

    enum DefaultAppError: LocalizedError {
        case invalidExtension
        case changeInProgress
        case noOriginalApplication
        case verificationFailed

        var errorDescription: String? {
            switch self {
            case .invalidExtension:
                return localized("Could not determine the file type for this extension.")
            case .changeInProgress:
                return localized("Another default application change is still in progress. Please try again after it finishes.")
            case .noOriginalApplication:
                return localized("This file type had no default application to restore. Choose a replacement in Finder’s Get Info window.")
            case .verificationFailed:
                return localized("macOS did not apply the requested default application. The saved settings have not been changed.")
            }
        }
    }

    /// macOS associates handlers with content types, which can cover several
    /// extensions. Keep one original handler per type across repeated changes.
    func setDefaultApp(_ appURL: URL?, forExtension ext: String, contentType: UTType? = nil) async throws {
        let key = ext.lowercased()
        guard !key.isEmpty else { throw DefaultAppError.invalidExtension }
        guard !changingDefaultApplication else { throw DefaultAppError.changeInProgress }
        changingDefaultApplication = true
        defer { changingDefaultApplication = false }

        var records: [String: SystemDefaultApp] = [:]
        if let data = defaults.data(forKey: Keys.systemDefaultApps) {
            records = try PropertyListDecoder().decode([String: SystemDefaultApp].self, from: data)
        }
        let recordedType = records.first { $0.value.extensions.contains(key) }?.key
        guard let type = recordedType.flatMap({ UTType($0) })
            ?? contentType ?? UTType(filenameExtension: key) else {
            throw DefaultAppError.invalidExtension
        }
        var map = defaultAppPathsByExtension
        if let appURL {
            var record = records[type.identifier] ?? SystemDefaultApp(
                originalAppPath: applicationForType(type)?.path,
                appPath: appURL.path,
                extensions: []
            )
            record.appPath = appURL.path
            if !record.extensions.contains(key) { record.extensions.append(key) }
            records[type.identifier] = record
            // Encode before changing the system handler so encoding errors
            // cannot leave an untracked system-wide change.
            let data = try PropertyListEncoder().encode(records)
            try await setApplicationForType(appURL, type)
            guard applicationForType(type)?.standardizedFileURL == appURL.standardizedFileURL else {
                throw DefaultAppError.verificationFailed
            }
            for alias in record.extensions { map[alias] = appURL.path }
            defaults.set(data, forKey: Keys.systemDefaultApps)
        } else if let record = records[type.identifier] {
            records.removeValue(forKey: type.identifier)
            let data = try PropertyListEncoder().encode(records)
            // Do not overwrite a newer choice made outside Seeker.
            let currentApp = applicationForType(type)?.standardizedFileURL
            if currentApp == nil || currentApp == URL(fileURLWithPath: record.appPath).standardizedFileURL {
                guard let originalPath = record.originalAppPath else {
                    throw DefaultAppError.noOriginalApplication
                }
                let originalURL = URL(fileURLWithPath: originalPath)
                try await setApplicationForType(originalURL, type)
                guard applicationForType(type)?.standardizedFileURL == originalURL.standardizedFileURL else {
                    throw DefaultAppError.verificationFailed
                }
            }
            defaults.set(data, forKey: Keys.systemDefaultApps)
            for alias in record.extensions { map.removeValue(forKey: alias) }
            map.removeValue(forKey: key)
        } else {
            // Legacy entries never changed macOS, so have nothing to restore.
            map.removeValue(forKey: key)
        }
        defaultAppPathsByExtension = map
    }

    var rememberLastLocation: Bool {
        get { defaults.bool(forKey: Keys.rememberLastLocation) }
        set { defaults.set(newValue, forKey: Keys.rememberLastLocation) }
    }

    /// When enabled, each directory remembers its own sort order, sort
    /// direction, view mode and hidden-file visibility via
    /// `DirectoryViewStateStore`. Defaults to on.
    var rememberViewPerFolder: Bool {
        get { defaults.object(forKey: Keys.rememberViewPerFolder) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.rememberViewPerFolder) }
    }

    // MARK: - Default Folder View

    /// Settings applied to folders the user hasn't customised. Stored as raw
    /// values because the `SortOrder` / `ViewMode` enums live in the view
    /// model layer.
    var defaultSortOrder: String {
        get { defaults.string(forKey: Keys.defaultSortOrder) ?? "Name" }
        set { defaults.set(newValue, forKey: Keys.defaultSortOrder) }
    }

    var defaultSortAscending: Bool {
        get { defaults.object(forKey: Keys.defaultSortAscending) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.defaultSortAscending) }
    }

    var defaultViewMode: String {
        get { defaults.string(forKey: Keys.defaultViewMode) ?? "List" }
        set { defaults.set(newValue, forKey: Keys.defaultViewMode) }
    }

    var defaultShowHiddenFiles: Bool {
        get { defaults.bool(forKey: Keys.defaultShowHiddenFiles) }
        set { defaults.set(newValue, forKey: Keys.defaultShowHiddenFiles) }
    }

    var showFileExtensions: Bool {
        get { defaults.object(forKey: Keys.showFileExtensions) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Keys.showFileExtensions) }
    }

    var showFavorites: Bool {
        get { defaults.object(forKey: Keys.showFavorites) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.showFavorites) }
    }

    var showInfoPanel: Bool {
        get { defaults.bool(forKey: Keys.showInfoPanel) }
        set { defaults.set(newValue, forKey: Keys.showInfoPanel) }
    }

    var showDualPane: Bool {
        get { defaults.object(forKey: Keys.showDualPane) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.showDualPane) }
    }

    var interfaceStyle: InterfaceStyle {
        get {
            guard let raw = defaults.string(forKey: Keys.interfaceStyle) else { return .macOS }
            return InterfaceStyle(rawValue: raw) ?? .macOS
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.interfaceStyle) }
    }

    var showSizeColumn: Bool {
        get { defaults.object(forKey: Keys.showSizeColumn) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: Keys.showSizeColumn)
            Self._cachedVisibleColumns = nil
        }
    }

    var showModifiedColumn: Bool {
        get { defaults.object(forKey: Keys.showModifiedColumn) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: Keys.showModifiedColumn)
            Self._cachedVisibleColumns = nil
        }
    }

    var showKindColumn: Bool {
        get { defaults.object(forKey: Keys.showKindColumn) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: Keys.showKindColumn)
            Self._cachedVisibleColumns = nil
        }
    }

    var columnOrder: [ColumnID] {
        get {
            guard let raw = defaults.stringArray(forKey: Keys.columnOrder) else {
                return ColumnID.allCases
            }
            let parsed = raw.compactMap { ColumnID(rawValue: $0) }
            // Ensure all columns are present
            let missing = ColumnID.allCases.filter { !parsed.contains($0) }
            return parsed + missing
        }
        set {
            defaults.set(newValue.map(\.rawValue), forKey: Keys.columnOrder)
            Self._cachedVisibleColumns = nil
        }
    }

    func isColumnVisible(_ column: ColumnID) -> Bool {
        switch column {
        case .size: return showSizeColumn
        case .modified: return showModifiedColumn
        case .kind: return showKindColumn
        }
    }

    func setColumnVisible(_ column: ColumnID, _ visible: Bool) {
        switch column {
        case .size: showSizeColumn = visible
        case .modified: showModifiedColumn = visible
        case .kind: showKindColumn = visible
        }
    }

    /// Cached `visibleColumnsOrdered`. The unfiltered/uncached version reads
    /// `UserDefaults` four times (once per column setting + once for the
    /// order array) and reallocates two arrays. SwiftUI calls this from row
    /// `body` closures, so caching it removes O(rows × columns) UserDefaults
    /// reads per redraw. Invalidated by the setters above.
    private static var _cachedVisibleColumns: [ColumnID]?
    var visibleColumnsOrdered: [ColumnID] {
        if let cached = Self._cachedVisibleColumns { return cached }
        let computed = columnOrder.filter { isColumnVisible($0) }
        Self._cachedVisibleColumns = computed
        return computed
    }

    var lastLeftPanePath: String? {
        get { defaults.string(forKey: Keys.leftPanePath) }
        set { defaults.set(newValue, forKey: Keys.leftPanePath) }
    }

    var lastRightPanePath: String? {
        get { defaults.string(forKey: Keys.rightPanePath) }
        set { defaults.set(newValue, forKey: Keys.rightPanePath) }
    }

    var lastLeftPaneViewMode: String? {
        get { defaults.string(forKey: Keys.leftPaneViewMode) }
        set { defaults.set(newValue, forKey: Keys.leftPaneViewMode) }
    }

    var lastRightPaneViewMode: String? {
        get { defaults.string(forKey: Keys.rightPaneViewMode) }
        set { defaults.set(newValue, forKey: Keys.rightPaneViewMode) }
    }

    func saveLocations(left: URL, right: URL, leftViewMode: String, rightViewMode: String) {
        lastLeftPanePath = left.path
        lastRightPanePath = right.path
        lastLeftPaneViewMode = leftViewMode
        lastRightPaneViewMode = rightViewMode
        defaults.synchronize()
    }

    func savedLeftURL() -> URL? {
        guard rememberLastLocation,
              let path = lastLeftPanePath else { return nil }
        let url = URL(fileURLWithPath: path)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func savedRightURL() -> URL? {
        guard rememberLastLocation,
              let path = lastRightPanePath else { return nil }
        let url = URL(fileURLWithPath: path)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - User Favorites

    /// Cached `Set<String>` of `userFavoritePaths` for O(1) membership
    /// tests. SwiftUI's favorite-toggle button reads `isUserFavorite`
    /// on every redraw and on every `currentURL` change, so keeping
    /// this in memory avoids repeated `UserDefaults.stringArray` reads
    /// + linear `Array.contains`.
    private var _favoritePathsCache: [String]?
    private var _favoritePathsSetCache: Set<String>?

    /// User-added sidebar favorite folder paths, in display order.
    var userFavoritePaths: [String] {
        get {
            if let cached = _favoritePathsCache { return cached }
            let value = defaults.stringArray(forKey: Keys.userFavorites) ?? []
            _favoritePathsCache = value
            _favoritePathsSetCache = Set(value)
            return value
        }
        set {
            _favoritePathsCache = newValue
            _favoritePathsSetCache = Set(newValue)
            defaults.set(newValue, forKey: Keys.userFavorites)
            NotificationCenter.default.post(name: .favoritesChanged, object: nil)
        }
    }

    func isUserFavorite(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        if _favoritePathsSetCache == nil {
            _ = userFavoritePaths   // populates the caches
        }
        return _favoritePathsSetCache?.contains(path) ?? false
    }

    /// Adds a folder to user favorites. No-op if already present or if
    /// the URL doesn't point to an existing directory.
    @discardableResult
    func addFavorite(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
              isDir.boolValue else { return false }
        let path = url.standardizedFileURL.path
        var current = userFavoritePaths
        guard !current.contains(path) else { return false }
        current.append(path)
        userFavoritePaths = current
        return true
    }

    @discardableResult
    func removeFavorite(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        var current = userFavoritePaths
        guard let idx = current.firstIndex(of: path) else { return false }
        current.remove(at: idx)
        userFavoritePaths = current
        return true
    }

    // MARK: - Keyboard Shortcuts

    private var shortcutCache: [ShortcutAction: KeyShortcut] = [:]
    /// Reverse map for matching an inbound `KeyShortcut` (built from an
    /// `NSEvent`) back to its `ShortcutAction`. Built lazily and
    /// invalidated whenever a shortcut is added, removed, or reset.
    /// Without this, `AppDelegate.matchConfiguredShortcut` walked
    /// `ShortcutAction.allCases` per keystroke, allocating a
    /// `Set<KeyModifier>` and decoding from `UserDefaults` for each
    /// uncached entry.
    private var shortcutReverseIndex: [KeyShortcut: ShortcutAction]?

    func shortcut(for action: ShortcutAction) -> KeyShortcut {
        if let cached = shortcutCache[action] { return cached }
        if let data = defaults.data(forKey: "shortcut_\(action.rawValue)"),
           let decoded = try? JSONDecoder().decode(KeyShortcut.self, from: data) {
            shortcutCache[action] = decoded
            return decoded
        }
        let fallback = action.defaultShortcut
        shortcutCache[action] = fallback
        return fallback
    }

    /// O(1) match for an inbound key event's resolved `KeyShortcut`.
    /// Returns the `ShortcutAction` bound to it, or `nil` if none.
    func action(matching shortcut: KeyShortcut) -> ShortcutAction? {
        if shortcutReverseIndex == nil {
            var map: [KeyShortcut: ShortcutAction] = [:]
            map.reserveCapacity(ShortcutAction.allCases.count)
            for action in ShortcutAction.allCases {
                map[self.shortcut(for: action)] = action
            }
            shortcutReverseIndex = map
        }
        return shortcutReverseIndex?[shortcut]
    }

    func setShortcut(_ shortcut: KeyShortcut, for action: ShortcutAction) {
        shortcutCache[action] = shortcut
        shortcutReverseIndex = nil
        if let data = try? JSONEncoder().encode(shortcut) {
            defaults.set(data, forKey: "shortcut_\(action.rawValue)")
        }
        NotificationCenter.default.post(name: .shortcutsChanged, object: nil)
    }

    func resetShortcut(for action: ShortcutAction) {
        shortcutCache.removeValue(forKey: action)
        shortcutReverseIndex = nil
        defaults.removeObject(forKey: "shortcut_\(action.rawValue)")
        NotificationCenter.default.post(name: .shortcutsChanged, object: nil)
    }

    func resetAllShortcuts() {
        shortcutCache.removeAll()
        shortcutReverseIndex = nil
        for action in ShortcutAction.allCases {
            defaults.removeObject(forKey: "shortcut_\(action.rawValue)")
        }
        NotificationCenter.default.post(name: .shortcutsChanged, object: nil)
    }
}

extension Notification.Name {
    static let shortcutsChanged = Notification.Name("shortcutsChanged")
    static let favoritesChanged = Notification.Name("favoritesChanged")
}

// MARK: - SwiftUI KeyboardShortcut conversion

import SwiftUI

extension KeyShortcut {
    var swiftUIKeyboardShortcut: KeyboardShortcut? {
        guard let keyEquivalent = swiftUIKeyEquivalent else { return nil }
        return KeyboardShortcut(keyEquivalent, modifiers: swiftUIModifiers)
    }

    private var swiftUIKeyEquivalent: KeyEquivalent? {
        switch key.lowercased() {
        case "⌫", "delete": return .delete
        case "⏎", "return": return .return
        case "⇥", "tab": return .tab
        case "space", " ": return .space
        case "⎋", "escape": return .escape
        case "↑", "uparrow": return .upArrow
        case "↓", "downarrow": return .downArrow
        case "←", "leftarrow": return .leftArrow
        case "→", "rightarrow": return .rightArrow
        case "home": return .home
        case "end": return .end
        case "pgup": return .pageUp
        case "pgdn": return .pageDown
        default:
            guard let char = key.lowercased().first else { return nil }
            return KeyEquivalent(char)
        }
    }

    private var swiftUIModifiers: SwiftUI.EventModifiers {
        var m: SwiftUI.EventModifiers = []
        if modifiers.contains(.command) { m.insert(.command) }
        if modifiers.contains(.shift) { m.insert(.shift) }
        if modifiers.contains(.option) { m.insert(.option) }
        if modifiers.contains(.control) { m.insert(.control) }
        return m
    }
}
