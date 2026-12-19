import SwiftUI
import AppKit

/// Shared right-hand explorer used by both the Find Duplicates and the
/// Compare Folders windows. It navigates to and highlights a target file
/// passed from the left-hand list, and lets the user browse, preview,
/// open, reveal, or trash files.
///
/// Standard macOS keyboard shortcuts are supported while the window is
/// key: **Space** quick-looks the active file, **⌘⌫** moves it to the
/// Trash. Deleting calls `onDeleted` so the host view can update its own
/// model (duplicate groups / difference lists) without a full re-scan.
struct TriageExplorerPanel: View {
    @Environment(AppState.self) private var appState

    /// The file the left-hand list asked to focus. Drives navigation and
    /// highlight, and is the fallback target for actions when the user
    /// hasn't clicked a different row inside this panel. Browse mode only.
    var targetURL: URL? = nil
    /// When non-nil the panel runs in **fixed-list** mode: it shows
    /// exactly these files (no folder navigation, no path bar) under a
    /// title header. Used by the compare window to show “only in A” /
    /// “only in B”. When nil the panel runs in browse mode driven by
    /// `targetURL`.
    var fixedURLs: [URL]? = nil
    /// Header title shown in fixed-list mode (e.g. the folder name).
    var headerTitle: String? = nil
    /// Optional single-letter badge (e.g. “A” / “B”) for the header.
    var headerBadge: String? = nil
    var headerBadgeColor: Color = .accentColor
    /// Message shown when the fixed list is empty.
    var emptyMessage: String = localized("Empty folder")
    /// Optional secondary label per file (fixed-list mode), e.g. a
    /// relative subpath shown under the name to disambiguate folders.
    var subtitles: [URL: String]? = nil
    var allowsIconView: Bool = false
    var usesFloatingQuickLook: Bool = false
    var similarityThreshold: Binding<Double>? = nil
    var similarityTotalCount: Int? = nil
    var footerStatusText: String? = nil
    /// Secondary comparison panels sync their target without stealing
    /// keyboard focus from the primary panel.
    var focusesOnTargetChange: Bool = true
    /// Invoked after a file is successfully moved to the Trash.
    var onDeleted: ((URL) -> Void)? = nil
    /// Invoked after an operation that may have changed the set of files
    /// beyond simple deletion (e.g. a batch rename), so a fixed-list host
    /// can re-derive its contents. No-op in browse mode (the panel
    /// reloads its own directory).
    var onChanged: (() -> Void)? = nil

    @State private var vm = FileExplorerViewModel()
    /// Cached `FileItem`s for fixed-list mode (rebuilt when `fixedURLs`
    /// changes) so the body doesn't re-`lstat` every file each render.
    @State private var fixedItems: [FileItem] = []
    @State private var fixedItemCache: [URL: FileItem] = [:]
    @State private var fixedLoadTask: Task<Void, Never>?
    @State private var fixedLoadID = UUID()
    /// Files selected inside this panel. Supports ⌘-click (toggle) and
    /// ⇧-click (range) like the main explorer. Falls back to `targetURL`
    /// for actions when empty in browse mode.
    @State private var selection: Set<URL> = []
    /// Anchor for ⇧-range selection and the "current" file for
    /// preview/open/reveal (single-file actions).
    @State private var anchorURL: URL?
    @State private var previewURL: URL?
    @State private var showPreview = false
    /// Drives the batch-rename sheet.
    @State private var showRename = false
    /// Drives keyboard focus so the list can receive Space / ⌘⌫ key
    /// presses (standard Finder shortcuts).
    @FocusState private var listFocused: Bool
    /// The window hosting this panel, captured so we can tell whether
    /// the app-wide ⌘⌫ menu shortcut was meant for us (i.e. we're key).
    @State private var hostWindow: NSWindow?
    @State private var showsIcons = true
    @State private var iconSize: CGFloat = 128
    @State private var iconPinchBase: CGFloat?
    @State private var iconGridColumnCount = 1
    @State private var renameText = ""

    /// Whether this panel shows a fixed list instead of a browsable dir.
    private var isFixed: Bool { fixedURLs != nil }

    /// The files currently displayed (fixed list or browsed directory).
    private var items: [FileItem] { isFixed ? fixedItems : vm.files }

    /// All files the delete action operates on, in display order. Uses
    /// the multi-selection, falling back to `targetURL` in browse mode.
    private var activeURLs: [URL] {
        if !selection.isEmpty {
            return items.map(\.url).filter { selection.contains($0) }
        }
        if !isFixed, let t = targetURL { return [t] }
        return []
    }

    /// The single file that preview / open / reveal act on.
    private var primaryURL: URL? {
        anchorURL ?? activeURLs.first
    }

    var body: some View {
        VStack(spacing: 0) {
            if isFixed {
                if footerStatusText == nil {
                    fixedHeader
                    Divider()
                }
            } else {
                pathBar
                Divider()
            }
            actionBar
            Divider()
            if items.isEmpty {
                emptyBody
            } else if isFixed, allowsIconView, showsIcons {
                iconGridBody
            } else {
                listBody
            }
            if let footerStatusText {
                Divider()
                HStack {
                    Text(footerStatusText)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.025))
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .background(WindowAccessor { hostWindow = $0 })
        .onAppear {
            if isFixed {
                rebuildFixed()
                DispatchQueue.main.async { listFocused = true }
            } else {
                syncToTarget()
            }
        }
        .onChange(of: targetURL) { _, _ in if !isFixed { syncToTarget() } }
        .onChange(of: fixedURLs) { _, _ in rebuildFixed() }
        .onDisappear {
            fixedLoadTask?.cancel()
            fixedLoadTask = nil
            fixedLoadID = UUID()
        }
        .onReceive(NotificationCenter.default.publisher(for: .filesDidChange)) { _ in
            if isFixed {
                fixedItemCache = [:]
                rebuildFixed()
            }
        }
        .onChange(of: anchorURL) { _, url in
            guard usesFloatingQuickLook, let url else { return }
            AppDelegate.shared?.updateQuickLookIfVisible(url: url, appState: appState)
        }
        // ⌘⌫ is an app-wide menu shortcut owned by the main window, so it
        // can't reach our List's `.onKeyPress`. The menu command posts
        // this when a helper window is key; act only if that's us.
        .onReceive(NotificationCenter.default.publisher(for: .triageMoveToTrashRequested)) { _ in
            // Scope to the focused panel (the compare window has two).
            if hostWindow?.isKeyWindow == true, listFocused { deleteActive() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .triageSelectAllRequested)) { _ in
            if hostWindow?.isKeyWindow == true, listFocused { selectAllItems() }
        }
        .sheet(isPresented: $showPreview) {
            if let url = previewURL {
                VStack(spacing: 0) {
                    QuickLookPreview(url: url)
                    HStack {
                        Text(url.lastPathComponent)
                            .font(.system(size: 11))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button(localized("Open")) { NSWorkspace.shared.open(url) }
                        Button(localized("Done")) { showPreview = false }
                            .keyboardShortcut(.defaultAction)
                    }
                    .padding(10)
                }
                .frame(minWidth: 640, minHeight: 460)
            }
        }
        .onChange(of: showPreview) { _, isShowing in
            // Return focus to the list when Quick Look closes so Space
            // can re-open it without an extra click.
            if !isShowing { DispatchQueue.main.async { listFocused = true } }
        }
        .sheet(isPresented: $showRename) {
            BatchRenameView(urls: activeURLs) { renamed in
                applyRenamed(renamed)
            }
        }
    }

    private func syncToTarget() {
        guard let url = targetURL else { return }
        selection = [url]
        anchorURL = url
        vm.revealAndSelect(url)
        if focusesOnTargetChange {
            DispatchQueue.main.async { listFocused = true }
        }
    }

    /// Rebuilds the cached `FileItem`s for fixed-list mode.
    private func rebuildFixed() {
        fixedLoadTask?.cancel()
        let loadID = UUID()
        fixedLoadID = loadID
        guard let urls = fixedURLs else {
            fixedLoadTask = nil
            fixedItems = []
            fixedItemCache = [:]
            return
        }
        let cached = fixedItemCache
        let present = Set(urls.map { $0.standardizedFileURL })
        fixedItems.removeAll { !present.contains($0.url.standardizedFileURL) }
        selection = selection.filter { present.contains($0.standardizedFileURL) }
        if let a = anchorURL, !present.contains(a.standardizedFileURL) { anchorURL = nil }

        fixedLoadTask = Task {
            guard let result = try? await BackgroundWork.run({
                var cache = cached
                var items: [FileItem] = []
                items.reserveCapacity(urls.count)
                for url in urls {
                    if Task.isCancelled { return (items: [FileItem](), cache: cached) }
                    let item = cache[url] ?? FileItem(url: url)
                    cache[url] = item
                    items.append(item)
                }
                return (items: items, cache: cache)
            }) else { return }
            guard !Task.isCancelled, fixedLoadID == loadID else { return }
            // Keep filtered-out metadata so adjusting a threshold doesn't re-stat it.
            fixedItemCache = result.cache
            fixedItems = result.items
            fixedLoadTask = nil
        }
    }

    /// Handles a row click with modifier keys: ⌘ toggles, ⇧ extends a
    /// range from the anchor, plain click selects just that row.
    private func selectRow(_ file: FileItem) {
        let flags = NSEvent.modifierFlags
        let url = file.url
        if flags.contains(.shift), let anchor = anchorURL,
           let from = indexOf(anchor), let to = indexOf(url) {
            let range = from <= to ? from...to : to...from
            selection = Set(items[range].map(\.url))
            // Anchor stays put so the range can be re-dragged.
        } else if flags.contains(.command) {
            if selection.contains(url) { selection.remove(url) } else { selection.insert(url) }
            anchorURL = url
        } else {
            selection = [url]
            anchorURL = url
        }
        listFocused = true
    }

    private func indexOf(_ url: URL) -> Int? {
        items.firstIndex { $0.url.standardizedFileURL == url.standardizedFileURL }
    }

    /// Opens a file (or navigates into a folder). Mirrors the main
    /// explorer's double-click behaviour. In fixed-list mode there is no
    /// in-panel navigation, so folders open in Finder instead.
    private func open(_ file: FileItem) {
        if isFixed {
            NSWorkspace.shared.open(file.url)
            return
        }
        if file.isDirectory && !file.isPackage {
            selection = []
            anchorURL = nil
            vm.navigateTo(file.url)
        } else {
            vm.openItem(file)
        }
    }

    private func previewActive() {
        guard let url = primaryURL else { return }
        if usesFloatingQuickLook {
            AppDelegate.shared?.toggleQuickLookPreview(for: url, appState: appState)
            return
        }
        if showPreview {
            showPreview = false
        } else {
            previewURL = url
            showPreview = true
        }
    }

    private func deleteActive() {
        let urls = activeURLs
        guard !urls.isEmpty else { return }
        let alert = NSAlert()
        if urls.count == 1 {
            alert.messageText = localized("Move “%@” to Trash?", urls[0].lastPathComponent)
        } else {
            alert.messageText = localized("Move %@ items to Trash?", urls.count)
        }
        alert.informativeText = localized(urls.count == 1 ? "The selected file will be moved to the Trash. You can recover it from there." : "The selected files will be moved to the Trash. You can recover them from there.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: localized("Move to Trash"))
        alert.addButton(withTitle: localized("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        // Clear selection immediately so the UI feels responsive, then do
        // the actual trash off the main thread — `trashItem` is a
        // synchronous syscall that can stall on large files, external
        // disks, or iCloud-evicted items, which froze the window right
        // after the user confirmed.
        selection = []
        anchorURL = nil
        Task {
            guard let result = try? await BackgroundWork.run({
                var done: [URL] = []
                var errors: [String] = []
                for url in urls {
                    if Task.isCancelled { break }
                    do {
                        _ = try TrashRestoreService.shared.trash(url)
                        done.append(url)
                    } catch {
                        errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                    }
                }
                return (done, errors)
            }) else { return }
            if !result.1.isEmpty {
                let alert = NSAlert()
                alert.messageText = localized("Some items could not be moved to Trash")
                alert.informativeText = result.1.prefix(10).joined(separator: "\n")
                alert.alertStyle = .warning
                alert.runModal()
            }
            guard !result.0.isEmpty else { return }
            for url in result.0 { onDeleted?(url) }
            if !isFixed { vm.loadFiles() }
            NotificationCenter.default.post(name: .filesDidChange, object: nil)
        }
    }

    /// Prompts for a destination folder and copies or moves the selected
    /// files there via `FileOperationManager` (progress + undo handled by
    /// the shared op manager, same as the main explorer's paste).
    private func copyOrMove(move: Bool) {
        let sources = activeURLs
        guard !sources.isEmpty else { return }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = move ? localized("Move Here") : localized("Copy Here")
        panel.message = move
            ? localized(sources.count == 1 ? "Choose a destination folder to move %@ item into" : "Choose a destination folder to move %@ items into", sources.count)
            : localized(sources.count == 1 ? "Choose a destination folder to copy %@ item into" : "Choose a destination folder to copy %@ items into", sources.count)
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        let movedURLs = sources
        if move {
            selection = []
            anchorURL = nil
            FileOperationManager.shared.startMove(sources: sources, to: dest) { _ in
                for url in movedURLs { onDeleted?(url) }
                if !isFixed { vm.loadFiles() }
            }
        } else {
            FileOperationManager.shared.startCopy(sources: sources, to: dest) { _ in
                // Copy leaves the originals in place, so the lists don't
                // change; the destination refreshes via the op manager.
            }
        }
    }

    /// Applies the result of a batch rename: refresh the listing and move
    /// the selection onto the renamed files.
    private func applyRenamed(_ renamed: [(from: URL, to: URL)]) {
        guard !renamed.isEmpty else { return }
        let newSelection = Set(renamed.map { $0.to })
        if isFixed {
            // Let the host re-derive its file set (names changed, which
            // may also change A/B uniqueness in the compare window).
            onChanged?()
        } else {
            vm.loadFiles()
        }
        selection = newSelection
        anchorURL = renamed.first?.to
        NotificationCenter.default.post(name: .filesDidChange, object: nil)
        DispatchQueue.main.async { listFocused = true }
    }

    // MARK: - Headers

    /// Title header shown in fixed-list mode in place of the path bar.
    private var fixedHeader: some View {
        HStack(spacing: 6) {
            if let badge = headerBadge {
                Text(badge)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 15, height: 15)
                    .background(Circle().fill(headerBadgeColor.opacity(0.85)))
            }
            if let title = headerTitle {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Text("\(items.count)")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.04))
    }

    // MARK: - Path bar

    private var pathBar: some View {
        HStack(spacing: 6) {
            Button {
                vm.navigateTo(vm.currentURL.deletingLastPathComponent())
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .help(localized("Enclosing folder"))
            .disabled(vm.currentURL.path == "/")

            Image(systemName: "folder.fill")
                .font(.system(size: 11))
                .foregroundColor(.accentColor)
            Text(vm.currentURL.path)
                .font(.system(size: 10))
                .lineLimit(1)
                .truncationMode(.head)
                .help(vm.currentURL.path)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.03))
    }

    // MARK: - Listing

    private var emptyBody: some View {
        VStack {
            Spacer()
            Text(emptyMessage)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var listBody: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(items) { file in
                    explorerRow(file)
                        .tag(file.url)
                        .id(file.id)
                        .listRowInsets(EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 6))
                        .listRowSeparator(.hidden)
                        .contentShape(Rectangle())
                        // Explicit selection (⌘/⇧ aware) + double-tap open.
                        // List's native focus-dependent highlight is
                        // unreliable here (the compare window has two
                        // lists), so we drive selection ourselves.
                        .onTapGesture(count: 2) { open(file) }
                        .simultaneousGesture(TapGesture(count: 1).onEnded {
                            selectRow(file)
                        })
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .focused($listFocused)
            // Standard Finder keys: Space quick-looks, ⌘⌫ trashes,
            // ⌘A selects everything.
            .onKeyPress(.space) {
                guard primaryURL != nil else { return .ignored }
                previewActive()
                return .handled
            }
            .onKeyPress(keys: [.delete, .deleteForward]) { press in
                guard press.modifiers.contains(.command), !activeURLs.isEmpty else { return .ignored }
                deleteActive()
                return .handled
            }
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                let delta = press.key == .upArrow ? -1 : 1
                guard moveLinearSelection(by: delta) else { return .ignored }
                if let anchorURL,
                   let selected = items.first(where: { $0.url == anchorURL }) {
                    withAnimation(.easeInOut(duration: 0.12)) {
                        proxy.scrollTo(selected.id, anchor: .center)
                    }
                }
                return .handled
            }
            .onChange(of: targetURL) { _, _ in if !isFixed { scrollToTarget(proxy) } }
            .onChange(of: vm.files) { _, _ in if !isFixed { scrollToTarget(proxy) } }
        }
    }

    private var iconGridBody: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: iconSize + 42, maximum: iconSize + 62), spacing: 8)],
                    spacing: 8
                ) {
                    ForEach(items) { file in
                        FileIconCell(
                            file: file,
                            iconSize: iconSize,
                            isLiveZooming: false,
                            isSelected: selection.contains(file.url),
                            isRenaming: false,
                            renameText: $renameText,
                            onCommitRename: {},
                            onCancelRename: {}
                        )
                        .equatable()
                        .id(file.id)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { open(file) }
                        .simultaneousGesture(TapGesture(count: 1).onEnded {
                            selectRow(file)
                        })
                    }
                }
                .padding(12)
                .background(
                    GeometryReader { geometry in
                        Color.clear
                            .onAppear { updateIconGridColumnCount(width: geometry.size.width) }
                            .onChange(of: geometry.size.width) { _, width in
                                updateIconGridColumnCount(width: width)
                            }
                            .onChange(of: iconSize) { _, _ in
                                updateIconGridColumnCount(width: geometry.size.width)
                            }
                    }
                )
            }
            .focusable()
            .focused($listFocused)
            .onKeyPress(.space) {
                guard primaryURL != nil else { return .ignored }
                previewActive()
                return .handled
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                guard moveIconSelection(for: press.key) else { return .ignored }
                if let anchorURL,
                   let selected = items.first(where: { $0.url == anchorURL }) {
                    withAnimation(.easeInOut(duration: 0.12)) {
                        proxy.scrollTo(selected.id, anchor: .center)
                    }
                }
                return .handled
            }
            .gesture(
                MagnifyGesture()
                    .onChanged { value in
                        if iconPinchBase == nil { iconPinchBase = iconSize }
                        let base = iconPinchBase ?? iconSize
                        iconSize = min(max(base * value.magnification, 32), 256)
                    }
                    .onEnded { _ in
                        iconPinchBase = nil
                        iconSize = nearestIconSize(to: iconSize)
                    }
            )
        }
    }

    private func updateIconGridColumnCount(width: CGFloat) {
        let cellWidth = iconSize + 42
        let availableWidth = max(0, width - 24)
        iconGridColumnCount = max(1, Int((availableWidth + 8) / (cellWidth + 8)))
    }

    private func moveIconSelection(for key: KeyEquivalent) -> Bool {
        guard !items.isEmpty else { return false }
        let currentIndex = anchorURL.flatMap(indexOf) ?? -1
        let delta: Int
        switch key {
        case .leftArrow: delta = -1
        case .rightArrow: delta = 1
        case .upArrow: delta = -iconGridColumnCount
        case .downArrow: delta = iconGridColumnCount
        default: return false
        }
        let nextIndex: Int
        if currentIndex < 0 {
            nextIndex = 0
        } else {
            nextIndex = min(max(currentIndex + delta, 0), items.count - 1)
        }
        let url = items[nextIndex].url
        selection = [url]
        anchorURL = url
        return true
    }

    private func moveLinearSelection(by delta: Int) -> Bool {
        guard !items.isEmpty else { return false }
        let currentIndex = anchorURL.flatMap(indexOf) ?? -1
        let nextIndex = currentIndex < 0
            ? 0
            : min(max(currentIndex + delta, 0), items.count - 1)
        let url = items[nextIndex].url
        selection = [url]
        anchorURL = url
        return true
    }

    private func nearestIconSize(to size: CGFloat) -> CGFloat {
        FileExplorerViewModel.iconZoomSteps
            .filter { $0 >= 32 && $0 <= 256 }
            .min(by: { abs($0 - size) < abs($1 - size) }) ?? size
    }

    /// Selects every visible file. Anchored on the first item so a
    /// following ⇧-click extends from a sensible point.
    private func selectAllItems() {
        selection = Set(items.map(\.url))
        anchorURL = items.first?.url
        listFocused = true
    }

    private func scrollToTarget(_ proxy: ScrollViewProxy) {
        guard let url = targetURL,
              let match = vm.files.first(where: {
                  $0.url.standardizedFileURL.path == url.standardizedFileURL.path
              }) else { return }
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.15)) {
                proxy.scrollTo(match.id, anchor: .center)
            }
        }
    }

    private func explorerRow(_ file: FileItem) -> some View {
        let isTarget = targetURL.map {
            file.url.standardizedFileURL.path == $0.standardizedFileURL.path
        } ?? false
        let isSelected = selection.contains(file.url)
        return HStack(spacing: 7) {
            Image(nsImage: SidebarRow.icon(for: file.url))
                .resizable()
                .frame(width: 16, height: 16)
            if let subtitle = subtitles?[file.url], !subtitle.isEmpty, subtitle != file.name {
                VStack(alignment: .leading, spacing: 1) {
                    Text(file.name)
                        .font(.system(size: 11, weight: (isTarget || isSelected) ? .semibold : .regular))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(subtitle)
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else {
                Text(file.name)
                    .font(.system(size: 11, weight: (isTarget || isSelected) ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Text(file.isDirectory ? "" : file.formattedSize)
                .font(.system(size: 9))
                .foregroundColor(.secondary)
                .monospacedDigit()
            if file.isDirectory {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.22)
                      : (isTarget ? Color.accentColor.opacity(0.10) : Color.clear))
        )
    }

    // MARK: - Actions

    private var actionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
            // Space → Quick Look. Standard macOS Finder behaviour.
            Button {
                previewActive()
            } label: {
                Image(systemName: "eye")
                    .font(.system(size: 12))
                    .frame(width: 22, height: 20)
            }
            .buttonStyle(.borderless)
            .disabled(primaryURL == nil)
            .help(localized("Quick Look (Space)"))

            Button {
                if let url = primaryURL { NSWorkspace.shared.open(url) }
            } label: {
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 12))
                    .frame(width: 22, height: 20)
            }
            .buttonStyle(.borderless)
            .disabled(primaryURL == nil)
            .help(localized("Open with the default app"))

            Button {
                let urls = activeURLs
                if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
            } label: {
                Image(systemName: "macwindow")
                    .font(.system(size: 12))
                    .frame(width: 22, height: 20)
            }
            .buttonStyle(.borderless)
            .disabled(activeURLs.isEmpty)
            .help(localized("Reveal in Finder"))

            Button {
                copyOrMove(move: false)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 12))
                    .frame(width: 22, height: 20)
            }
            .buttonStyle(.borderless)
            .disabled(activeURLs.isEmpty)
            .help(localized("Copy to a folder…"))

            Button {
                copyOrMove(move: true)
            } label: {
                Image(systemName: "arrow.right.doc.on.clipboard")
                    .font(.system(size: 12))
                    .frame(width: 22, height: 20)
            }
            .buttonStyle(.borderless)
            .disabled(activeURLs.isEmpty)
            .help(localized("Move to a folder…"))

            Button {
                showRename = true
            } label: {
                Image(systemName: "character.cursor.ibeam")
                    .font(.system(size: 12))
                    .frame(width: 22, height: 20)
            }
            .buttonStyle(.borderless)
            .disabled(activeURLs.isEmpty)
            .help(localized("Batch rename…"))

            // ⌘⌫ → move to Trash. Standard macOS Finder behaviour.
            Button(role: .destructive) {
                deleteActive()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12))
                    .frame(width: 22, height: 20)
            }
            .buttonStyle(.borderless)
            .disabled(activeURLs.isEmpty)
            .help(localized("Move to Trash (⌘⌫)"))

            if activeURLs.count > 1 {
                Text(localized("%@ selected", activeURLs.count))
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .monospacedDigit()
                    .fixedSize()
                    .padding(.leading, 4)
            }

            if isFixed, allowsIconView {
                Spacer(minLength: 8)
                Picker("", selection: $showsIcons) {
                    Image(systemName: "list.bullet").tag(false)
                    Image(systemName: "square.grid.2x2").tag(true)
                }
                .pickerStyle(.segmented)
                .controlSize(.mini)
                .frame(width: 58)
                .help(localized("List or Icons"))

                if showsIcons {
                    Image(systemName: "photo")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                    Slider(value: $iconSize, in: 32...256, step: 8)
                        .controlSize(.mini)
                        .frame(width: 100)
                        .help(localized("Icon Size"))
                }
            }

            if let threshold = similarityThreshold {
                Divider()
                    .frame(height: 16)
                    .padding(.horizontal, 6)
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                Text(localized("Minimum similarity"))
                    .font(.system(size: 10, weight: .medium))
                    .fixedSize()
                Slider(value: threshold, in: 0.4...0.95, step: 0.01)
                    .controlSize(.mini)
                    .frame(width: 150)
                Text("\(Int((threshold.wrappedValue * 100).rounded()))%")
                    .font(.system(size: 10, weight: .semibold))
                    .monospacedDigit()
                    .frame(width: 34, alignment: .trailing)
                if let total = similarityTotalCount {
                    Text(localized("%@ of %@ images", items.count, total))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                        .fixedSize()
                }
            }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        }
        .background(Color.primary.opacity(0.02))
    }
}

/// Captures the `NSWindow` hosting a SwiftUI view so app-wide handlers
/// can tell whether this view's window is currently key.
private struct WindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onResolve(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onResolve(nsView.window) }
    }
}
