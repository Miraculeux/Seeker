import SwiftUI
import AppKit

struct PaneView: View {
    private static let currentBreadcrumbID = "current-breadcrumb"

    var pane: PaneState
    @Environment(AppState.self) var appState
    @Environment(AppTheme.self) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let side: AppState.PaneSide
    @FocusState private var isFilterFocused: Bool

    /// When `true`, the breadcrumb is replaced by a text field where the
    /// user can type or paste an absolute path (Windows-Explorer-style).
    @State private var isEditingPath: Bool = false
    @State private var pathInputText: String = ""
    @FocusState private var isPathInputFocused: Bool

    var isActive: Bool {
        appState.activePane == side
    }

    private var viewModeBinding: Binding<FileExplorerViewModel.ViewMode> {
        Binding(
            get: { pane.activeTab.viewMode },
            set: { pane.activeTab.viewMode = $0 }
        )
    }

    private var searchTextBinding: Binding<String> {
        Binding(
            get: { pane.activeTab.searchText },
            set: { pane.activeTab.searchText = $0 }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            paneToolbar
            fileArea
            paneStatusBar
        }
        .background(paneBackground)
        .clipShape(RoundedRectangle(cornerRadius: theme.isExplorer ? 0 : 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: theme.isExplorer ? 0 : 8, style: .continuous)
                .strokeBorder(
                    isActive
                        ? ThemePalette(style: theme.interfaceStyle, colorScheme: colorScheme).accent.opacity(theme.isExplorer ? 0.65 : 0.5)
                        : ThemePalette(style: theme.interfaceStyle, colorScheme: colorScheme).border,
                    lineWidth: isActive ? (theme.isExplorer ? 1 : 1.5) : 0.5
                )
        )
        .shadow(color: .black.opacity(theme.isExplorer ? 0 : (isActive ? 0.08 : 0.03)), radius: isActive ? 8 : 3, y: 2)
        .padding(theme.isExplorer ? 0 : 4)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        updatePaneFrame(geo)
                    }
                    .onChange(of: geo.frame(in: .global)) { _, _ in
                        updatePaneFrame(geo)
                    }
            }
        )
        // Respond to the global "edit path" request (⌘⇧G / Go menu).
        // Only the active pane reacts; the inactive pane ignores the
        // bump so a single keypress never affects both sides.
        .onChange(of: appState.pathEditRequestID) { _, _ in
            guard isActive else { return }
            beginEditingPath()
        }
    }

    @ViewBuilder
    private var paneBackground: some View {
        if theme.isExplorer {
            ThemePalette(style: theme.interfaceStyle, colorScheme: colorScheme).contentBackground
        } else {
            Rectangle().fill(.ultraThinMaterial)
        }
    }

    private func updatePaneFrame(_ geo: GeometryProxy) {
        let frame = geo.frame(in: .global)
        // Frames are @ObservationIgnored on AppState, but writing the
        // same value twice is still wasteful. The mouse-down monitor
        // tolerates eventual consistency, so a small epsilon is fine.
        let current = side == .left ? appState.leftPaneFrame : appState.rightPaneFrame
        guard !framesAreClose(current, frame) else { return }
        if side == .left {
            appState.leftPaneFrame = frame
        } else {
            appState.rightPaneFrame = frame
        }
    }

    private func framesAreClose(_ a: CGRect, _ b: CGRect) -> Bool {
        let eps: CGFloat = 0.5
        return abs(a.origin.x - b.origin.x) < eps
            && abs(a.origin.y - b.origin.y) < eps
            && abs(a.size.width - b.size.width) < eps
            && abs(a.size.height - b.size.height) < eps
    }

    // MARK: - Tab Bar

    private var tabBar: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Array(pane.tabs.enumerated()), id: \.element.id) { index, tab in
                        ModernTabItem(
                            title: tab.tabTitle,
                            isSelected: index == pane.activeTabIndex,
                            isActivePane: isActive,
                            onSelect: {
                                pane.selectTab(index)
                                appState.activePane = side
                            },
                            onClose: pane.tabs.count > 1 ? {
                                pane.closeTab(at: index)
                            } : nil
                        )
                    }
                }
                .padding(.horizontal, 6)
            }

            Spacer(minLength: 4)

            Button {
                pane.addTab()
                appState.activePane = side
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.secondary)
                    .frame(width: 22, height: 22)
                    .background(Color.primary.opacity(0.04))
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .buttonStyle(.borderless)
            .help(localized("New Tab (⌘T)"))
            .padding(.trailing, 8)
        }
        .frame(height: 34)
        .background(theme.isExplorer
            ? ThemePalette(style: theme.interfaceStyle, colorScheme: colorScheme).chromeBackground
            : Color.primary.opacity(0.02))
    }

    // MARK: - Pane Toolbar

    private var paneToolbar: some View {
        HStack(spacing: 5) {
            // Navigation pills
            HStack(spacing: 2) {
                NavButton(icon: "chevron.left", action: pane.activeTab.goBack, disabled: !pane.activeTab.canGoBack)
                    .help(localized("Back"))
                NavButton(icon: "chevron.right", action: pane.activeTab.goForward, disabled: !pane.activeTab.canGoForward)
                    .help(localized("Forward"))
                NavButton(icon: "chevron.up", action: pane.activeTab.goUp, disabled: !pane.activeTab.canGoUp)
                    .help(localized("Enclosing Folder"))
                if appState.showDualPane {
                    NavButton(icon: "arrow.left.arrow.right", action: {
                        let otherPane = side == .left ? appState.rightPane : appState.leftPane
                        pane.activeTab.navigateTo(otherPane.activeTab.currentURL)
                    }, disabled: false)
                    .help(localized("Go to Other Pane's Location"))
                }
            }
            .padding(2)
            .background(theme.isExplorer
                ? ThemePalette(style: theme.interfaceStyle, colorScheme: colorScheme).controlBackground
                : Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            // Path breadcrumb / editable path input.
            // Clicking the empty area of the breadcrumb (or the pencil
            // icon) switches into a Windows-Explorer-style text field
            // where the user can type or paste an absolute path.
            pathBar

            // While the user is editing a path, hide the secondary
            // toolbar widgets so the text field can stretch to the full
            // available width. Crucial in narrow panes where the field
            // would otherwise be squeezed down to a few characters.
            if !isEditingPath {
                // View mode picker
                Picker("", selection: viewModeBinding) {
                    Image(systemName: "list.bullet").tag(FileExplorerViewModel.ViewMode.list)
                    Image(systemName: "square.grid.2x2").tag(FileExplorerViewModel.ViewMode.icons)
                    Image(systemName: "rectangle.split.3x1").tag(FileExplorerViewModel.ViewMode.columns)
                }
                .pickerStyle(.segmented)
                .frame(width: 96)
                .controlSize(.small)
                .help(localized("View as List / Icons / Columns"))

                // Icon-zoom slider, only shown in icon view. Live updates use
                // `setIconSizeLive` so we don't write `UserDefaults` and post a
                // cross-pane notification on every micro-step. The commit
                // happens once the user releases the slider via
                // `Slider(onEditingChanged:)`.
                if pane.activeTab.viewMode == .icons {
                    HStack(spacing: 2) {
                        NavButton(
                            icon: "minus.magnifyingglass",
                            action: { pane.activeTab.zoomIconsOut() },
                            disabled: pane.activeTab.iconSize <= SettingsManager.iconSizeMin
                        )
                        .help(localized("Zoom out (⌘-)"))
                        Slider(
                            value: Binding(
                                get: { Double(pane.activeTab.iconSize) },
                                set: { pane.activeTab.setIconSizeLive(CGFloat($0)) }
                            ),
                            in: Double(SettingsManager.iconSizeMin)...Double(SettingsManager.iconSizeMax),
                            onEditingChanged: { editing in
                                if !editing {
                                    pane.activeTab.commitIconSize(pane.activeTab.iconSize)
                                }
                            }
                        )
                        .controlSize(.mini)
                        .frame(width: 70)
                        NavButton(
                            icon: "plus.magnifyingglass",
                            action: { pane.activeTab.zoomIconsIn() },
                            disabled: pane.activeTab.iconSize >= SettingsManager.iconSizeMax
                        )
                        .help(localized("Zoom in (⌘+)"))
                    }
                }

                // Refresh button
                NavButton(icon: "arrow.clockwise", action: { pane.activeTab.loadFiles() }, disabled: false)
                    .help(localized("Refresh"))

                // Auto Preview: slideshow current selection (2+) or all
                // previewable items in the current folder.
                let autoPreviewItems = autoPreviewToolbarURLs()
                NavButton(
                    icon: "play.rectangle.on.rectangle",
                    action: {
                        guard let panel = AppDelegate.shared?.quickLookPanel else { return }
                        if panel.isAutoPreviewing {
                            panel.stopAutoPreview()
                            panel.close()
                        } else {
                            panel.startAutoPreview(
                                urls: autoPreviewItems,
                                startingAt: pane.activeTab.selectedFile?.url,
                                interval: SettingsManager.shared.autoPreviewInterval
                            )
                        }
                    },
                    disabled: autoPreviewItems.count < 2
                )
                .help(autoPreviewItems.count < 2
                      ? localized("Auto Preview (needs 2+ previewable items)")
                      : localized("Auto Preview (%@ items)", autoPreviewItems.count))

                // Show hidden files
                NavButton(icon: pane.activeTab.showHiddenFiles ? "eye" : "eye.slash", action: {
                    pane.activeTab.showHiddenFiles.toggle()
                    pane.activeTab.loadFiles()
                }, disabled: false)
                .help(pane.activeTab.showHiddenFiles ? localized("Hide Hidden Files") : localized("Show Hidden Files"))

                // Filter field
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundColor(.secondary.opacity(0.6))
                    TextField(localized("Filter (* and ?)"), text: searchTextBinding)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .focused($isFilterFocused)
                        .onChange(of: pane.activeTab.searchText) { pane.activeTab.refilter() }
                    if !pane.activeTab.searchText.isEmpty {
                        Button {
                            pane.activeTab.searchText = ""
                            pane.activeTab.refilter()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundColor(.secondary.opacity(0.5))
                        }
                        .buttonStyle(.borderless)
                        .help(localized("Clear Filter"))
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.04))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .frame(width: 140)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(theme.isExplorer
            ? ThemePalette(style: theme.interfaceStyle, colorScheme: colorScheme).chromeBackground
            : Color.primary.opacity(0.015))
    }

    // MARK: - Path Bar (breadcrumb / editable input)

    @ViewBuilder
    private var pathBar: some View {
        if isEditingPath {
            pathTextField
        } else {
            pathBreadcrumb
        }
    }

    private var pathBreadcrumb: some View {
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 1) {
                        let components = pane.activeTab.pathComponents
                        ForEach(0..<components.count, id: \.self) { index in
                            if index > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 7, weight: .semibold))
                                    .foregroundColor(.secondary.opacity(0.35))
                                    .padding(.horizontal, 1)
                            }
                            BreadcrumbButton(
                                label: components[index].0,
                                isLast: index == components.count - 1
                            ) {
                                pane.activeTab.navigateTo(components[index].1)
                            }
                            .id(index == components.count - 1
                                ? Self.currentBreadcrumbID
                                : "breadcrumb-\(index)")
                        }
                    }
                }
                .onAppear { scrollToCurrentBreadcrumb(proxy) }
                .onChange(of: pane.activeTab.currentURL) { _, _ in
                    scrollToCurrentBreadcrumb(proxy)
                }
            }
            // Empty-space click target lives OUTSIDE the ScrollView. Putting
            // a `maxWidth: .infinity` view inside a horizontal ScrollView
            // proposes an infinite content width which makes SwiftUI grow
            // the surrounding toolbar row taller than expected.
            Color.clear
                .frame(minWidth: 8)
                .contentShape(Rectangle())
                .onTapGesture { beginEditingPath() }
            // Pencil affordance — discoverable trigger for path editing.
            Button(action: beginEditingPath) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.secondary.opacity(0.7))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(localized("Edit path (⌘L)"))
        }
        .frame(height: 22)
        .padding(.horizontal, theme.isExplorer ? 5 : 0)
        .background(theme.isExplorer
            ? ThemePalette(style: theme.interfaceStyle, colorScheme: colorScheme).controlBackground
            : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: theme.isExplorer ? 3 : 0, style: .continuous))
        .overlay {
            if theme.isExplorer {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(ThemePalette(style: theme.interfaceStyle, colorScheme: colorScheme).border, lineWidth: 1)
            }
        }
        // Right-click anywhere in the breadcrumb to switch to text input,
        // matching common file-manager affordances.
        .contextMenu {
            Button(localized("Edit Path")) { beginEditingPath() }
            Button(localized("Copy Path")) {
                let path = pane.activeTab.currentURL.path
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            }
        }
    }

    private func scrollToCurrentBreadcrumb(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            proxy.scrollTo(Self.currentBreadcrumbID, anchor: .trailing)
        }
    }

    private var pathTextField: some View {
        HStack(spacing: 4) {
            Image(systemName: "folder")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.secondary.opacity(0.7))
            TextField(localized("Enter path…"), text: $pathInputText, onCommit: commitPathInput)
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .focused($isPathInputFocused)
                .onExitCommand { cancelEditingPath() }
                .onSubmit { commitPathInput() }
            if !pathInputText.isEmpty {
                Button {
                    pathInputText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary.opacity(0.5))
                }
                .buttonStyle(.borderless)
                .help(localized("Clear"))
            }
            Button(action: cancelEditingPath) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.secondary.opacity(0.7))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(localized("Cancel (Esc)"))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .frame(maxWidth: .infinity)
        .frame(height: 22)
    }

    private func beginEditingPath() {
        pathInputText = displayPath(for: pane.activeTab.currentURL)
        isEditingPath = true
        appState.activePane = side
        // Defer focus until the TextField is in the view tree.
        DispatchQueue.main.async { isPathInputFocused = true }
    }

    private func cancelEditingPath() {
        isEditingPath = false
        isPathInputFocused = false
        pathInputText = ""
    }

    private func commitPathInput() {
        let trimmed = pathInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            cancelEditingPath()
            return
        }
        guard let url = resolvePathInput(trimmed) else {
            NSSound.beep()
            return
        }
        cancelEditingPath()
        pane.activeTab.navigateTo(url)
        appState.activePane = side
    }

    /// Resolves user input into an existing directory URL. Accepts:
    /// - `~` and `~user` style home shortcuts (via `NSString.expandingTildeInPath`)
    /// - `file://` URLs (with or without percent-encoding)
    /// - Absolute or relative POSIX paths (relative paths resolve against
    ///   the current tab's directory, matching Windows Explorer behavior)
    /// Returns `nil` when the path doesn't exist or points to a file.
    private func resolvePathInput(_ raw: String) -> URL? {
        var candidate = raw
        // Strip surrounding quotes (drag-and-drop from terminal often
        // includes them).
        if candidate.count >= 2,
           (candidate.hasPrefix("\"") && candidate.hasSuffix("\"")) ||
           (candidate.hasPrefix("'") && candidate.hasSuffix("'")) {
            candidate = String(candidate.dropFirst().dropLast())
        }

        let resolvedURL: URL
        if candidate.lowercased().hasPrefix("file://") {
            guard let u = URL(string: candidate) ?? URL(string: candidate.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "") else {
                return nil
            }
            resolvedURL = u
        } else {
            let expanded = (candidate as NSString).expandingTildeInPath
            if expanded.hasPrefix("/") {
                resolvedURL = URL(fileURLWithPath: expanded)
            } else {
                // Relative path — resolve against current directory.
                resolvedURL = URL(
                    fileURLWithPath: expanded,
                    relativeTo: pane.activeTab.currentURL
                ).standardizedFileURL
            }
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolvedURL.path, isDirectory: &isDir) else {
            return nil
        }
        // If the user typed a file path, navigate to its containing folder.
        if !isDir.boolValue {
            return resolvedURL.deletingLastPathComponent()
        }
        return resolvedURL
    }

    /// Full directory path used as the initial text when entering edit mode.
    /// Avoid abbreviating the home directory as `~`: in the compact address
    /// field that glyph can resemble a dash and hides the current location.
    private func displayPath(for url: URL) -> String {
        url.standardizedFileURL.path
    }

    // MARK: - File Area

    private var fileArea: some View {
        FileContentView(viewModel: pane.activeTab, side: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Ordered URLs to feed into the Auto Preview slideshow when the
    /// toolbar button is tapped. Uses the active tab's display order.
    /// - 2+ selected items → those (excluding non-package folders).
    /// - Otherwise → every previewable item in the current listing.
    private func autoPreviewToolbarURLs() -> [URL] {
        let tab = pane.activeTab
        let selected = tab.selectedFileIDs
        let source: [FileItem]
        if selected.count >= 2 {
            source = tab.files.filter { selected.contains($0.id) }
        } else {
            source = tab.files
        }
        return source.compactMap { item in
            guard !item.isDirectory || item.isPackage else { return nil }
            return item.url
        }
    }

    // MARK: - Status Bar

    private var paneStatusBar: some View {
        // Extract a value-typed snapshot so the leaf view can short-circuit
        // its diff on equality. Previously this section's HStack tree was
        // re-evaluated on every observable mutation in the active tab \u2014
        // including selection-only changes that don't affect this strip.
        let sel = pane.activeTab.selectedFile
        return PaneStatusBar(
            isActive: isActive,
            itemCount: pane.activeTab.files.count,
            selectionName: sel?.name,
            selectionSize: (sel?.isDirectory == false) ? sel?.formattedSize : nil,
            freeSpace: FreeSpaceCache.shared.formatted(for: pane.activeTab.currentURL)
        )
        .equatable()
    }
}

/// Leaf view for the bottom status strip. Conforms to `Equatable` so
/// SwiftUI skips re-rendering the strip when nothing it actually depends
/// on has changed.
private struct PaneStatusBar: View, @MainActor Equatable {
    let isActive: Bool
    let itemCount: Int
    let selectionName: String?
    let selectionSize: String?
    let freeSpace: String?
    @Environment(AppTheme.self) private var theme
    @Environment(\.colorScheme) private var colorScheme

    static func == (lhs: PaneStatusBar, rhs: PaneStatusBar) -> Bool {
        lhs.isActive == rhs.isActive
            && lhs.itemCount == rhs.itemCount
            && lhs.selectionName == rhs.selectionName
            && lhs.selectionSize == rhs.selectionSize
            && lhs.freeSpace == rhs.freeSpace
    }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                Circle()
                    .fill(isActive
                        ? ThemePalette(style: theme.interfaceStyle, colorScheme: colorScheme).accent
                        : Color.secondary.opacity(0.3))
                    .frame(width: 5, height: 5)
                Text(localized("%@ items", itemCount))
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundColor(.secondary)
            }

            if let name = selectionName {
                Text("\u{B7}").foregroundColor(.secondary.opacity(0.3))
                Text(name)
                    .font(.system(size: 10, design: .rounded))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                if let size = selectionSize {
                    Text(size)
                        .font(.system(size: 10, design: .rounded))
                        .foregroundColor(.secondary.opacity(0.6))
                }
            }

            Spacer()

            if let space = freeSpace {
                Text(localized("%@ free", space))
                    .font(.system(size: 10, design: .rounded))
                    .foregroundColor(.secondary.opacity(0.5))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(theme.isExplorer
            ? ThemePalette(style: theme.interfaceStyle, colorScheme: colorScheme).chromeBackground
            : Color.primary.opacity(0.02))
    }
}

/// Caches `volumeAvailableCapacityForImportantUsage` results per volume.
///
/// `volumeAvailableCapacityForImportantUsage` is documented as expensive
/// (it queries the volume daemon). The status bar reads it from `body`,
/// which fires on every selection / hover / focus change — without caching
/// this is one of the hottest items in Instruments. We refresh on volume
/// mount/unmount notifications and at most every 5 seconds otherwise.
@MainActor
final class FreeSpaceCache {
    static let shared = FreeSpaceCache()

    private struct Entry {
        var formatted: String
        var fetchedAt: Date
    }
    private var byVolume: [URL: Entry] = [:]
    /// Maps an arbitrary `currentURL` to its containing volume URL.
    /// Avoids re-running the `volumeURLKey` resource lookup (a syscall)
    /// on every cache hit \u2014 status bar reads this per body redraw.
    private var volumeURLByPath: [URL: URL] = [:]
    private let ttl: TimeInterval = 5.0

    private init() {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification,
                     NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.byVolume.removeAll()
                    self?.volumeURLByPath.removeAll()
                }
            }
        }
    }

    func formatted(for url: URL) -> String? {
        let volumeURL: URL
        if let cached = volumeURLByPath[url] {
            volumeURL = cached
        } else {
            volumeURL = (try? url.resourceValues(forKeys: [.volumeURLKey]))?.volume ?? url
            volumeURLByPath[url] = volumeURL
            // Bound the path\u2192volume map; entries are tiny but unbounded
            // growth across long sessions is wasteful.
            if volumeURLByPath.count > 256 {
                volumeURLByPath.removeAll(keepingCapacity: true)
                volumeURLByPath[url] = volumeURL
            }
        }
        if let entry = byVolume[volumeURL],
           Date().timeIntervalSince(entry.fetchedAt) < ttl {
            return entry.formatted
        }
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let bytes = values.volumeAvailableCapacityForImportantUsage else { return nil }
        let str = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        byVolume[volumeURL] = Entry(formatted: str, fetchedAt: Date())
        return str
    }
}

// MARK: - Navigation Button

struct NavButton: View {
    let icon: String
    let action: () -> Void
    let disabled: Bool
    @State private var hovering = false
    @Environment(AppTheme.self) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(disabled ? .secondary.opacity(0.25) : (hovering ? .primary : .secondary))
                .frame(width: 24, height: 22)
                .background(hovering && !disabled
                    ? ThemePalette(style: theme.interfaceStyle, colorScheme: colorScheme).hover
                    : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(.borderless)
        .disabled(disabled)
        .onHover { hovering = $0 }
    }
}

// MARK: - Breadcrumb Button

struct BreadcrumbButton: View {
    let label: String
    let isLast: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(AppTheme.self) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: isLast ? .medium : .regular))
                .foregroundColor(isLast ? .primary : .secondary.opacity(0.7))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(hovering
                    ? ThemePalette(style: theme.interfaceStyle, colorScheme: colorScheme).hover
                    : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(.borderless)
        .onHover { hovering = $0 }
    }
}

// MARK: - Modern Tab Item

struct ModernTabItem: View {
    let title: String
    let isSelected: Bool
    let isActivePane: Bool
    let onSelect: () -> Void
    let onClose: (() -> Void)?

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                .lineLimit(1)
                .foregroundColor(isSelected ? .primary : .secondary.opacity(0.7))

            if let onClose = onClose, (hovering || isSelected) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundColor(.secondary.opacity(0.5))
                        .frame(width: 14, height: 14)
                        .background(hovering ? Color.primary.opacity(0.08) : Color.clear)
                        .clipShape(Circle())
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Group {
                if isSelected {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(.background)
                        .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                } else {
                    Color.clear
                }
            }
        )
        .overlay(
            Group {
                if isSelected && isActivePane {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.15), lineWidth: 0.5)
                }
            }
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
        .animation(.easeInOut(duration: 0.15), value: isSelected)
        .animation(.easeInOut(duration: 0.1), value: hovering)
    }
}

// MARK: - Share Button

struct ShareButton: View {
    @Bindable var viewModel: FileExplorerViewModel
    @State private var hovering = false

    var body: some View {
        Button {
            let urls = viewModel.effectiveSelection.map(\.url)
            guard !urls.isEmpty else { return }
            let picker = NSSharingServicePicker(items: urls)
            if let window = NSApp.keyWindow, let contentView = window.contentView {
                let point = contentView.convert(NSEvent.mouseLocation, from: nil)
                picker.show(relativeTo: NSRect(origin: point, size: .zero), of: contentView, preferredEdge: .minY)
            }
        } label: {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(hasSelection ? (hovering ? .primary : .secondary) : .secondary.opacity(0.25))
                .frame(width: 24, height: 22)
                .background(hovering && hasSelection ? Color.primary.opacity(0.06) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(.borderless)
        .disabled(!hasSelection)
        .onHover { hovering = $0 }
        .help(localized("Share"))
    }

    private var hasSelection: Bool {
        viewModel.selectedFile != nil || !viewModel.selectedFileIDs.isEmpty
    }
}
