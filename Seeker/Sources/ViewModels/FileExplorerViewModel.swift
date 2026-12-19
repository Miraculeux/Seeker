import Foundation
import Observation
import AppKit

extension Notification.Name {
    static let explorerDidNavigate = Notification.Name("explorerDidNavigate")
    static let columnSettingsChanged = Notification.Name("columnSettingsChanged")
    static let filesDidChange = Notification.Name("filesDidChange")
    static let iconSizeDidChange = Notification.Name("iconSizeDidChange")
    /// Posted when the global "Move to Trash" menu shortcut (⌘⌫) fires
    /// while a standalone helper window (duplicate finder / folder
    /// compare) is key. The key window's triage panel handles it so the
    /// shortcut acts on that window's selection, not the main window's.
    static let triageMoveToTrashRequested = Notification.Name("triageMoveToTrashRequested")
    /// Posted when ⌘A fires while a helper window is key. The key
    /// window's triage panel selects all of its files.
    static let triageSelectAllRequested = Notification.Name("triageSelectAllRequested")
}

@MainActor @Observable
class FileExplorerViewModel: Identifiable {
    let id = UUID()
    var currentURL: URL {
        didSet {
            _cachedPathComponents = nil
            _standardizedCurrentURL = currentURL.standardizedFileURL
        }
    }
    /// Cache of `currentURL.standardizedFileURL`. The cross-tab change
    /// notifier compares this against the affected directory once per
    /// fan-out; recomputing the standardisation each time was visible
    /// when many tabs were open.
    @ObservationIgnored private var _standardizedCurrentURL: URL
    /// Sorted, unfiltered listing as loaded from disk. Source of truth for
    /// the visible `files` list — filter changes do not touch the disk.
    private var allFiles: [FileItem] = []
    /// Immediate non-directory files loaded for the current folder. Unlike
    /// `files`, this excludes search filtering and expanded tree descendants.
    var currentDirectoryBatchRenameURLs: [URL] {
        allFiles.lazy.filter { !$0.isDirectory }.map(\.url)
    }
    /// Sorted, unfiltered children of each expanded directory, keyed by
    /// the parent's `FileItem.ID`. Built lazily on the first expansion of
    /// each directory; refreshed when `loadFiles()` reloads the tab.
    @ObservationIgnored private var childrenByParentID: [FileItem.ID: [FileItem]] = [:]
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var sortTask: Task<Void, Never>?
    @ObservationIgnored private var childTasks: [FileItem.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var expandedRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var listingRevision: UInt64 = 0
    /// Set of directory ids whose children should be flattened into the
    /// visible `files` list under their parent row. Persisted across
    /// reloads of the current tab; cleared on `navigateTo(_:)`.
    var expandedDirectoryIDs: Set<FileItem.ID> = []
    /// Directories that have an in-flight child enumeration. Used by the
    /// row UI to show a spinner instead of the disclosure chevron.
    var loadingDirectoryIDs: Set<FileItem.ID> = []
    /// Tree depth (number of ancestors) per displayed row. Top-level rows
    /// are depth 0. Rebuilt by `rebuildVisibleFiles()` whenever the
    /// expansion / filter / sort state changes.
    @ObservationIgnored private var rowDepthByID: [FileItem.ID: Int] = [:]
    /// Currently displayed (filtered) files. Maintained alongside an O(1)
    /// id→index lookup so `selectedFile`/`selectedFiles` don't rebuild a
    /// dictionary on every access.
    var files: [FileItem] = [] {
        didSet {
            var idx: [FileItem.ID: Int] = [:]
            idx.reserveCapacity(files.count)
            for (i, f) in files.enumerated() { idx[f.id] = i }
            fileIndex = idx
            _cachedSelectedFiles = nil
            _cachedSelectedFilesToken = nil
        }
    }
    private var fileIndex: [FileItem.ID: Int] = [:]
    var selectionAnchor: FileItem?
    var selectedFileIDs: Set<FileItem.ID> = [] {
        didSet {
            if selectedFileIDs != oldValue {
                _cachedSelectedFiles = nil
                _cachedSelectedFilesToken = nil
            }
        }
    }
    /// Memoized result of `selectedFiles`. Many callers (info pane,
    /// effectiveSelection, toolbar predicates) read this several times per
    /// render; rebuilding the Set every time was O(n) on the selection.
    @ObservationIgnored private var _cachedSelectedFiles: Set<FileItem>?
    @ObservationIgnored private var _cachedSelectedFilesToken: Int?
    var iconGridColumnCount: Int = 1

    /// Icon-grid icon edge length, mirrored into `SettingsManager` so the
    /// value persists across launches and propagates to the other pane via
    /// `.iconSizeDidChange`.
    ///
    /// During continuous gestures (pinch, slider drag) callers should use
    /// `setIconSizeLive(_:)` so we don't hit `UserDefaults` and broadcast
    /// to other panes on every tick — then call `commitIconSize(_:)`
    /// once the value stabilises.
    var iconSize: CGFloat = SettingsManager.shared.iconSize {
        didSet {
            // Clamp without re-entering didSet: compute the clamped value
            // and bail if it differs from the assigned value (the recursive
            // re-assign below will fire didSet again with the clean value).
            let clamped = min(max(iconSize, SettingsManager.iconSizeMin), SettingsManager.iconSizeMax)
            if clamped != iconSize {
                iconSize = clamped
                return
            }
            // Suppress the persist + cross-pane broadcast when nothing
            // actually changed (e.g. commit at the same value the slider
            // already settled at).
            guard clamped != oldValue else { return }
            guard !_iconSizeSuppressBroadcast else { return }
            SettingsManager.shared.iconSize = clamped
            NotificationCenter.default.post(
                name: .iconSizeDidChange, object: self,
                userInfo: ["size": clamped]
            )
        }
    }
    /// When true, a continuous icon-zoom gesture (pinch / slider drag) is
    /// in progress. Cells consult this in their `.task(id:)` to avoid
    /// firing QL/disk thumbnail lookups for every intermediate bucket
    /// the gesture passes through; the final commit re-fires loads at
    /// the resting bucket only.
    var isLiveZooming: Bool = false

    /// When true, the `iconSize` setter skips persistence + broadcast.
    /// Used during continuous gestures so we don't churn UserDefaults
    /// and re-render other panes on every micro-update.
    private var _iconSizeSuppressBroadcast: Bool = false

    var selectedFile: FileItem? {
        if let anchor = selectionAnchor, selectedFileIDs.contains(anchor.id) {
            return anchor
        }
        guard let firstID = selectedFileIDs.first,
              let i = fileIndex[firstID] else { return nil }
        return files[i]
    }

    var selectedFiles: Set<FileItem> {
        // Combine selection-id set hash with the files-array identity
        // (count is sufficient because `files`'s didSet already clears the
        // cache on any reassignment) so we rebuild only when something
        // actually changed.
        let token = selectedFileIDs.hashValue &+ files.count
        if let cached = _cachedSelectedFiles, _cachedSelectedFilesToken == token {
            return cached
        }
        var result = Set<FileItem>()
        result.reserveCapacity(selectedFileIDs.count)
        for id in selectedFileIDs {
            if let i = fileIndex[id] { result.insert(files[i]) }
        }
        _cachedSelectedFiles = result
        _cachedSelectedFilesToken = token
        return result
    }
    var pathHistory: [URL] = []
    var historyIndex: Int = -1
    var sortOrder: SortOrder = .name {
        didSet { persistViewStateIfNeeded() }
    }
    var sortAscending: Bool = true {
        didSet { persistViewStateIfNeeded() }
    }
    var showHiddenFiles: Bool = false {
        didSet { persistViewStateIfNeeded() }
    }
    var searchText: String = ""
    var isSearching: Bool = false
    var renamingFile: FileItem?
    var renameText: String = ""
    var errorMessage: String?
    var showError: Bool = false
    var fileMutationStatus: String?
    var viewMode: ViewMode = .list {
        didSet {
            // Switching between list (tree-capable) and icon / column
            // (flat) views must rebuild `files`: in non-list modes the
            // flattened-tree representation would surface child rows
            // without any indentation cue, which is confusing.
            if oldValue != viewMode { rebuildVisibleFiles() }
            persistViewStateIfNeeded()
        }
    }
    var undoStack: [UndoableAction] = []

    enum UndoableAction: Sendable {
        case trash(originalURLs: [URL], trashURLs: [URL])
        case create(url: URL)
        case rename(oldURL: URL, newURL: URL)
        case copy(destinationURLs: [URL])
        case move(originalURLs: [URL], destinationURLs: [URL])
    }

    private var canPerformUndo: Bool {
        fileMutationStatus == nil
            && !FileOperationManager.shared.operations.contains { !$0.isFinished && (!$0.isCancelled || !$0.isQueued) }
    }

    var canUndo: Bool { !undoStack.isEmpty && canPerformUndo }

    var canRestoreFromTrash: Bool {
        let items = effectiveSelection
        return fileMutationStatus == nil && !items.isEmpty
            && items.allSatisfy { TrashDiagnostics.isTrashDirectory($0.url.deletingLastPathComponent()) }
    }

    // Clipboard for copy/cut operations. Main-actor isolated (like the rest
    // of this type) so the compiler enforces single-threaded access.
    static var clipboard: [URL] = []
    static var clipboardIsCut: Bool = false

    enum ViewMode: String, CaseIterable {
        case list = "List"
        case icons = "Icons"
        case columns = "Columns"
    }

    enum SortOrder: String, CaseIterable, Sendable {
        case name = "Name"
        case date = "Date Modified"
        case size = "Size"
        case kind = "Kind"
    }

    private let _observer = UncheckedSendableBox<Any?>(nil)
    private let _zoomObserver = UncheckedSendableBox<Any?>(nil)
    @ObservationIgnored private let trashService: TrashRestoreService
    @ObservationIgnored private let trashRoots: [URL]?

    init(url: URL = FileManager.default.homeDirectoryForCurrentUser,
         trashService: TrashRestoreService = .shared,
         trashRoots: [URL]? = nil) {
        self.trashService = trashService
        self.trashRoots = trashRoots
        self.currentURL = url
        self._standardizedCurrentURL = url.standardizedFileURL
        navigateTo(url)
        _observer.value = NotificationCenter.default.addObserver(
            forName: .filesDidChange, object: nil, queue: .main
        ) { [weak self] notification in
            guard let self, notification.object as AnyObject? !== self else { return }
            // Extract the affected dir on the notification's queue (.main),
            // before hopping into the MainActor isolation context.
            let affectedDir = notification.userInfo?[Self.affectedDirKey] as? URL
            MainActor.assumeIsolated {
                // A tab also displays the contents of expanded directories.
                if let dir = affectedDir {
                    // Compare by path (not URL) so a trailing-slash
                    // mismatch doesn't defeat the check: source dirs are
                    // derived via deletingLastPathComponent() (which adds a
                    // trailing slash), while a pane's currentURL from
                    // navigation has none. standardizedFileURL keeps the
                    // slash, so URL equality would wrongly differ.
                    let here = self._standardizedCurrentURL.path
                    let changed = dir.standardizedFileURL.path
                    if here != changed && !TrashDiagnostics.isTrashLocation(self.currentURL) {
                        let id = URL(fileURLWithPath: changed, isDirectory: true).absoluteString
                        guard self.expandedDirectoryIDs.contains(id) else {
                            self.invalidateChildListing(id)
                            return
                        }
                    }
                }
                if TrashDiagnostics.isTrashLocation(self.currentURL) {
                    TrashCache.shared.invalidate()
                }
                self.loadFiles()
            }
        }
        // Mirror icon-zoom changes from the other pane so both pane
        // grids stay in lockstep.
        _zoomObserver.value = NotificationCenter.default.addObserver(
            forName: .iconSizeDidChange, object: nil, queue: .main
        ) { [weak self] notification in
            guard let self, notification.object as AnyObject? !== self else { return }
            let size = notification.userInfo?["size"] as? CGFloat
            MainActor.assumeIsolated {
                if let s = size, s != self.iconSize {
                    // Assign without re-broadcasting (didSet skips equal values).
                    self.iconSize = s
                }
            }
        }
    }

    deinit {
        if let observer = _observer.value {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = _zoomObserver.value {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Icon Zoom

    /// Discrete zoom levels (in points). Step-based so ⌘+/⌘− land on the
    /// same values regardless of which key the user pressed first, and so
    /// pinch gestures snap to predictable sizes. Top end matches Finder.
    nonisolated static let iconZoomSteps: [CGFloat] = [16, 24, 32, 48, 64, 96, 128, 160, 192, 256, 320, 384, 448, 512]

    func zoomIconsIn() {
        let next = Self.iconZoomSteps.first(where: { $0 > iconSize }) ?? Self.iconZoomSteps.last!
        commitIconSize(next)
    }

    func zoomIconsOut() {
        let prev = Self.iconZoomSteps.last(where: { $0 < iconSize }) ?? Self.iconZoomSteps.first!
        commitIconSize(prev)
    }

    func resetIconZoom() {
        commitIconSize(SettingsManager.iconSizeDefault)
    }

    /// Sets the icon size from a continuous source (pinch, slider drag)
    /// without persisting or broadcasting. Cheap enough to call on every
    /// gesture tick. Caller must invoke `commitIconSize(_:)` when the
    /// value stabilises (typically gesture end) so the change is saved
    /// and mirrored to the other pane.
    func setIconSizeLive(_ size: CGFloat) {
        if !isLiveZooming { isLiveZooming = true }
        _iconSizeSuppressBroadcast = true
        iconSize = size
        _iconSizeSuppressBroadcast = false
    }

    /// Persists `size` and broadcasts to other panes. Use after a
    /// continuous gesture finishes, or for any one-shot change
    /// (keyboard shortcut, menu item).
    func commitIconSize(_ size: CGFloat) {
        // Force the didSet broadcast even if the live setter already
        // moved iconSize to this value during the gesture.
        let clamped = min(max(size, SettingsManager.iconSizeMin), SettingsManager.iconSizeMax)
        if iconSize == clamped {
            // Re-emit so the other pane and UserDefaults pick it up
            // even though our local property didn't change value.
            SettingsManager.shared.iconSize = clamped
            NotificationCenter.default.post(
                name: .iconSizeDidChange, object: self,
                userInfo: ["size": clamped]
            )
        } else {
            iconSize = clamped
        }
        // Releasing the live-zoom flag triggers cells' .task(id:) to
        // fire one final exact-bucket render at the resting size.
        if isLiveZooming { isLiveZooming = false }
    }

    /// Back-compat alias that now persists. Existing call sites that
    /// just want a one-shot change keep working.
    func setIconSize(_ size: CGFloat) {
        commitIconSize(size)
    }

    // MARK: - Navigation

    func navigateTo(_ url: URL) {
        if currentURL != url || pathHistory.isEmpty {
            if historyIndex < pathHistory.count - 1 {
                pathHistory = Array(pathHistory.prefix(historyIndex + 1))
            }
            pathHistory.append(url)
            historyIndex = pathHistory.count - 1
        }
        openLocation(url)
    }

    private func openLocation(_ url: URL) {
        cancelLoading()
        currentURL = url
        searchText = ""
        isSearching = false
        selectionAnchor = nil
        selectedFileIDs = []
        // Leaving the current directory invalidates the tree expansion
        // state — child caches are keyed by URL but it's confusing for
        // the user if previously-expanded folders stay expanded after a
        // navigation. Collapse everything.
        expandedDirectoryIDs.removeAll()
        loadingDirectoryIDs.removeAll()
        childrenByParentID.removeAll()
        rowDepthByID.removeAll()

        // Apply any per-directory saved view state (sort / view mode /
        // hidden files) BEFORE loadFiles() so its enumeration sorts with
        // the restored order in one pass rather than re-sorting after.
        applySavedViewState(for: url)

        loadFiles()

        // Notify so AppState can persist location
        NotificationCenter.default.post(name: .explorerDidNavigate, object: nil)
    }

    /// When true, mutations to the sort / view-mode / hidden-file state are
    /// NOT written back to `DirectoryViewStateStore`. Set while restoring a
    /// directory's saved state (or applying the launch-time global view
    /// mode) so restoring doesn't immediately re-record the same values.
    @ObservationIgnored private var suppressViewStatePersist = false

    /// Record the current directory's sort / view-mode / hidden-file state.
    /// No-op while the per-folder feature is disabled or during restore.
    /// A folder matching the defaults drops its entry instead of storing a
    /// redundant one.
    private func persistViewStateIfNeeded() {
        guard !suppressViewStatePersist,
              SettingsManager.shared.rememberViewPerFolder else { return }
        let state = DirectoryViewState(
            sortOrder: sortOrder.rawValue,
            sortAscending: sortAscending,
            viewMode: viewMode.rawValue,
            showHiddenFiles: showHiddenFiles
        )
        if state == DirectoryViewState.appDefault {
            DirectoryViewStateStore.shared.removeState(for: currentURL)
        } else {
            DirectoryViewStateStore.shared.setState(state, for: currentURL)
        }
    }

    /// Apply a directory's saved view state, falling back to the app defaults
    /// so an uncustomised folder resets instead of inheriting the settings of
    /// the folder we just came from.
    private func applySavedViewState(for url: URL) {
        guard SettingsManager.shared.rememberViewPerFolder else { return }
        let state = DirectoryViewStateStore.shared.state(for: url)
            ?? DirectoryViewState.appDefault
        suppressViewStatePersist = true
        defer { suppressViewStatePersist = false }
        if let order = SortOrder(rawValue: state.sortOrder) { sortOrder = order }
        sortAscending = state.sortAscending
        showHiddenFiles = state.showHiddenFiles
        if let mode = ViewMode(rawValue: state.viewMode) { viewMode = mode }
    }

    /// Set the view mode without recording it as this directory's saved
    /// per-folder state. Used by launch restore of the global last-used
    /// pane view mode so it doesn't overwrite a directory's own record.
    func applyViewModeWithoutPersisting(_ mode: ViewMode) {
        suppressViewStatePersist = true
        defer { suppressViewStatePersist = false }
        viewMode = mode
    }

    func loadFiles() {
        cancelLoading()
        // Snapshot all main-actor state needed for the off-main enumeration,
        // then hop back to assign results. Bulk `URLResourceValues` keys are
        // batched by Foundation in a single getattrlistbulk sweep — far
        // cheaper than per-file lstat + NSWorkspace.isFilePackage in init.
        let url = currentURL.standardizedFileURL
        let options: FileManager.DirectoryEnumerationOptions =
            showHiddenFiles ? [] : [.skipsHiddenFiles]
        let isTrash = TrashDiagnostics.isTrashLocation(url)
        let trashRoots = self.trashRoots
        let token = nextLoadToken()

        loadTask = Task { [weak self] in
            do {
                let result = try await BackgroundWork.run {
                    if isTrash {
                        return Self.loadTrash(roots: trashRoots)
                    }
                    return (items: try Self.enumerate(url: url, options: options) ?? [], errors: [String]())
                }
                guard let self, self.currentLoadToken == token else { return }
                let sorted = try await self.sortedForCurrentOrder(result.items)
                guard !Task.isCancelled, self.currentLoadToken == token else { return }
                self.allFiles = sorted
                self.listingRevision &+= 1
                self.rebuildVisibleFiles(afterReload: true)
                self.applyPendingSelection()
                self.loadTask = nil
                self.refreshExpandedChildren()
                if !result.errors.isEmpty {
                    self.showFileError(result.errors.joined(separator: "\n"))
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.currentLoadToken == token else { return }
                self.loadTask = nil
                self.showFileError(localized("Could not load folder: %@", error.localizedDescription))
            }
        }
    }

    func cancelLoading() {
        loadTask?.cancel()
        loadTask = nil
        sortTask?.cancel()
        sortTask = nil
        expandedRefreshTask?.cancel()
        expandedRefreshTask = nil
        for task in childTasks.values { task.cancel() }
        childTasks.removeAll()
        loadingDirectoryIDs.removeAll()
    }

    /// URL that should be selected once the next `loadFiles()` completes.
    /// Used by `revealAndSelect(_:)` so callers from outside the explorer
    /// (e.g. the duplicate-finder sheet) can highlight a specific file
    /// after navigating to its parent directory.
    @ObservationIgnored private var pendingSelectionURL: URL?
    /// When set, the next successful `applyPendingSelection()` also opens
    /// the inline rename editor on the resolved item. Used by
    /// `createNewFolder` / `createNewFile` so the rename TextField focuses
    /// on the row only after `loadFiles()` has reloaded the listing.
    @ObservationIgnored private var pendingRenameOnSelect: Bool = false

    private func applyPendingSelection() {
        guard let target = pendingSelectionURL else { return }
        let standardizedPath = target.standardizedFileURL.path
        if let match = files.first(where: {
            // Compare on `path` rather than the full URL: directory URLs
            // returned by `contentsOfDirectory` carry a trailing slash
            // while ones built via `appendingPathComponent(name)` do not,
            // and `standardizedFileURL` preserves that distinction.
            $0.url.standardizedFileURL.path == standardizedPath
        }) {
            pendingSelectionURL = nil
            selectedFileIDs = [match.id]
            selectionAnchor = match
            if pendingRenameOnSelect {
                pendingRenameOnSelect = false
                // Defer the rename one runloop so SwiftUI mounts the
                // newly-appeared row (with selection) before we flip it
                // into editing mode. Setting renamingFile in the same
                // tick as `files` left the TextField unfocused because
                // its `.onAppear` ran before the focus binding was wired
                // into the responder chain.
                let item = match
                DispatchQueue.main.async { [weak self] in
                    self?.beginRename(item)
                }
            }
        }
        // If no match yet (listing not loaded, or hidden by filter),
        // leave the pending URL set so a later loadFiles() can catch it.
    }

    /// Navigate to `url`'s parent directory and select `url` once the
    /// listing has loaded. If already in the parent, selects immediately.
    func revealAndSelect(_ url: URL) {
        let parent = url.deletingLastPathComponent()
        pendingSelectionURL = url
        if currentURL.standardizedFileURL == parent.standardizedFileURL {
            // Already there \u2014 either files are loaded (apply now) or a
            // load is in flight (handler will apply on completion).
            applyPendingSelection()
        } else {
            navigateTo(parent)
        }
    }

    /// Off-actor directory enumeration. Returns `nil` on error so the
    /// caller can decide whether to fall back to a special-cased path
    /// (e.g. Trash via Finder AppleScript).
    private nonisolated static func enumerate(
        url: URL,
        options: FileManager.DirectoryEnumerationOptions
    ) throws -> [FileItem]? {
        try Task.checkCancellation()
        if ComputerLocation.isRoot(url) {
            return try ComputerLocation.files()
        }
        let fm = FileManager.default
        let keys = FileItem.prefetchKeys
        let contents: [URL]
        do {
            contents = try fm.contentsOfDirectory(
                at: url, includingPropertiesForKeys: keys, options: options
            )
        } catch {
            // Try resolving symlinks as a one-shot retry.
            let resolved = url.resolvingSymlinksInPath()
            guard let alt = try? fm.contentsOfDirectory(
                at: resolved, includingPropertiesForKeys: keys, options: options
            ) else { return nil }
            return try Self.buildItems(from: alt, keys: keys)
        }
        return try Self.buildItems(from: contents, keys: keys)
    }

    private nonisolated static func buildItems(from urls: [URL], keys: [URLResourceKey]) throws -> [FileItem] {
        let keySet = Set(keys)
        var items: [FileItem] = []
        items.reserveCapacity(urls.count)
        for u in urls {
            try Task.checkCancellation()
            let rv = (try? u.resourceValues(forKeys: keySet)) ?? URLResourceValues()
            items.append(FileItem(url: u, resourceValues: rv))
        }
        return items
    }

    /// Monotonically increasing token used to drop stale `loadFiles()`
    /// results when navigation happens faster than enumeration completes.
    private var _loadToken: UInt64 = 0
    private var currentLoadToken: UInt64 { _loadToken }
    private func nextLoadToken() -> UInt64 {
        _loadToken &+= 1
        return _loadToken
    }

    /// Apply the in-memory filter to a sorted listing. Cheap (O(n) string
    /// compare) and does not touch the disk — safe to call on every keystroke.
    private func applyFilter(to items: [FileItem]) -> [FileItem] {
        guard !searchText.isEmpty else { return items }
        return items.filter { FileNameMatcher.matches($0.name, query: searchText) }
    }

    /// Re-apply the search filter to the current listing without re-reading
    /// from disk. Bind this to `searchText` changes instead of `loadFiles()`.
    func refilter() {
        rebuildVisibleFiles()
    }

    // MARK: - Tree Expansion (Finder-style list view)

    /// Whether `file` is a directory whose children can be expanded inline.
    /// Packages (`.app`, `.bundle`, …) are treated as opaque files.
    func isExpandable(_ file: FileItem) -> Bool {
        file.isDirectory && !file.isPackage
    }

    /// `true` when `file`'s children are currently inlined into `files`.
    func isExpanded(_ file: FileItem) -> Bool {
        expandedDirectoryIDs.contains(file.id)
    }

    /// `true` while an off-actor child enumeration is in flight for `file`.
    func isLoadingChildren(_ file: FileItem) -> Bool {
        loadingDirectoryIDs.contains(file.id)
    }

    /// Tree depth of `file` in the visible `files` list. Top-level rows
    /// are depth 0; each expanded ancestor adds one level of indent.
    func depth(of file: FileItem) -> Int {
        rowDepthByID[file.id] ?? 0
    }

    /// Position of `file` in the visible rows, or 0 if it's not present.
    /// Used by the list view to drive alternating row backgrounds without
    /// pulling the whole `files` index into the view.
    func fileRowIndex(_ file: FileItem) -> Int {
        fileIndex[file.id] ?? 0
    }

    /// Toggle inline expansion of `file`. No-op on non-directories or
    /// packages.
    func toggleExpanded(_ file: FileItem) {
        guard isExpandable(file) else { return }
        if expandedDirectoryIDs.contains(file.id) {
            collapseDirectory(file)
        } else {
            expandDirectory(file)
        }
    }

    /// Insert `file.id` into the expansion set and rebuild the visible
    /// rows. If the children have not been enumerated yet (or were
    /// dropped after a reload) an off-actor enumeration is dispatched.
    func expandDirectory(_ file: FileItem) {
        guard isExpandable(file) else { return }
        expandedDirectoryIDs.insert(file.id)
        if childrenByParentID[file.id] != nil {
            rebuildVisibleFiles()
            return
        }
        loadChildren(of: file)
    }

    /// Drop `file.id` from the expansion set and any descendant rows that
    /// are no longer visible. Selection / anchor pointing at hidden rows
    /// is cleared so subsequent arrow-key navigation has a valid anchor.
    func collapseDirectory(_ file: FileItem) {
        guard expandedDirectoryIDs.remove(file.id) != nil else { return }
        childTasks.removeValue(forKey: file.id)?.cancel()
        loadingDirectoryIDs.remove(file.id)
        // Compute the set of ids that were visible *under* `file` before
        // the rebuild so we can prune selection.
        let removed = Self.collectDescendantIDs(
            of: file.id,
            childrenByParentID: childrenByParentID,
            expanded: expandedDirectoryIDs.union([file.id])
        )
        if !removed.isEmpty {
            selectedFileIDs.subtract(removed)
            if let anchor = selectionAnchor, removed.contains(anchor.id) {
                selectionAnchor = file
            }
        }
        // A pending refresh skips collapsed folders, so don't reuse their old listing.
        if loadTask != nil || expandedRefreshTask != nil {
            invalidateChildListing(file.id)
        }
        rebuildVisibleFiles()
    }

    private func invalidateChildListing(_ id: FileItem.ID) {
        if childrenByParentID.removeValue(forKey: id) != nil {
            listingRevision &+= 1
        }
    }

    /// Off-actor enumeration of `file`'s direct children. Updates the
    /// children cache and rebuilds the visible rows when complete.
    private func loadChildren(of file: FileItem) {
        guard !loadingDirectoryIDs.contains(file.id) else { return }
        loadingDirectoryIDs.insert(file.id)
        let parentID = file.id
        let dirURL = file.url.standardizedFileURL
        let options: FileManager.DirectoryEnumerationOptions =
            showHiddenFiles ? [] : [.skipsHiddenFiles]
        let token = currentLoadToken
        childTasks[parentID] = Task { [weak self] in
            do {
                let items = try await BackgroundWork.run {
                    try Self.enumerate(url: dirURL, options: options) ?? []
                }
                guard let self, self.currentLoadToken == token else { return }
                let sorted = try await self.sortedForCurrentOrder(items)
                guard !Task.isCancelled, self.currentLoadToken == token,
                      self.expandedDirectoryIDs.contains(parentID) else { return }
                self.loadingDirectoryIDs.remove(parentID)
                self.childTasks[parentID] = nil
                self.childrenByParentID[parentID] = sorted
                self.listingRevision &+= 1
                self.rebuildVisibleFiles()
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.currentLoadToken == token else { return }
                self.loadingDirectoryIDs.remove(parentID)
                self.childTasks[parentID] = nil
                self.showFileError(localized("Could not expand folder: %@", error.localizedDescription))
            }
        }
    }

    /// Refresh cached children for every directory the user has expanded
    /// (including nested ones). Called from `loadFiles()` so newly-created
    /// or deleted files surface without requiring a manual collapse.
    private func refreshExpandedChildren() {
        expandedRefreshTask?.cancel()
        let ids = expandedDirectoryIDs
        guard !ids.isEmpty else { return }
        let token = currentLoadToken
        let options: FileManager.DirectoryEnumerationOptions =
            showHiddenFiles ? [] : [.skipsHiddenFiles]
        expandedRefreshTask = Task { [weak self] in
            do {
                let listings = try await BackgroundWork.run {
                    var result: [FileItem.ID: [FileItem]] = [:]
                    for id in ids {
                        try Task.checkCancellation()
                        guard let url = URL(string: id) else { continue }
                        result[id] = try Self.enumerate(url: url.standardizedFileURL, options: options) ?? []
                    }
                    return result
                }
                guard let self, self.currentLoadToken == token else { return }
                while !Task.isCancelled {
                    let order = self.sortOrder
                    let ascending = self.sortAscending
                    let sorted = try await BackgroundWork.run {
                        try listings.mapValues { try Self.sortItems($0, order: order, ascending: ascending) }
                    }
                    guard !Task.isCancelled, self.currentLoadToken == token else { return }
                    if order != self.sortOrder || ascending != self.sortAscending { continue }
                    for (id, items) in sorted where self.expandedDirectoryIDs.contains(id) {
                        self.childrenByParentID[id] = items
                    }
                    self.listingRevision &+= 1
                    self.rebuildVisibleFiles(afterReload: true)
                    self.expandedRefreshTask = nil
                    break
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.currentLoadToken == token else { return }
                self.expandedRefreshTask = nil
                self.showFileError(localized("Could not refresh folders: %@", error.localizedDescription))
            }
        }
    }

    /// Walk the cached tree under `parentID` and return every descendant
    /// id that is currently flattened into the visible rows.
    private static func collectDescendantIDs(
        of parentID: FileItem.ID,
        childrenByParentID: [FileItem.ID: [FileItem]],
        expanded: Set<FileItem.ID>
    ) -> Set<FileItem.ID> {
        var out: Set<FileItem.ID> = []
        var stack: [FileItem.ID] = [parentID]
        while let id = stack.popLast() {
            guard let children = childrenByParentID[id] else { continue }
            for child in children {
                out.insert(child.id)
                if expanded.contains(child.id) {
                    stack.append(child.id)
                }
            }
        }
        return out
    }

    /// Recompute `files` (and `rowDepthByID`) from `allFiles`, the
    /// expansion set, and any cached children. In list view the rows
    /// are flattened depth-first; in icon / column view only the
    /// top-level filtered listing is exposed so tree state is
    /// transparent when the user is not in the list view.
    private func rebuildVisibleFiles(afterReload: Bool = false) {
        var out: [FileItem] = []
        var depths: [FileItem.ID: Int] = [:]
        var seen: Set<FileItem.ID> = []
        let treeMode = (viewMode == .list)

        func walk(_ items: [FileItem], _ depth: Int) {
            let visible = applyFilter(to: items)
            out.reserveCapacity(out.count + visible.count)
            for item in visible {
                // Guard against the same id appearing twice in the flattened
                // listing — duplicates cause SwiftUI's diffable containers
                // (List / LazyVStack) to render only the first occurrence
                // while still reserving a layout slot for the second, which
                // shows up as a phantom empty row and breaks arrow-key
                // navigation through that position.
                guard seen.insert(item.id).inserted else {
                    if let l = lastDuplicateLog, l == item.id { continue }
                    lastDuplicateLog = item.id
                    print("[Seeker] dropped duplicate row id=\(item.id)")
                    continue
                }
                out.append(item)
                if depth > 0 { depths[item.id] = depth }
                if treeMode,
                   expandedDirectoryIDs.contains(item.id),
                   let children = childrenByParentID[item.id] {
                    walk(children, depth + 1)
                }
            }
        }
        walk(allFiles, 0)
        if afterReload {
            // Only prune previously displayed rows; column selections can live outside this listing.
            let removed = selectedFileIDs.filter { fileIndex[$0] != nil && !seen.contains($0) }
            if !removed.isEmpty { selectedFileIDs.subtract(removed) }
            if let anchor = selectionAnchor, fileIndex[anchor.id] != nil, !seen.contains(anchor.id) {
                selectionAnchor = nil
            }
        }
        rowDepthByID = depths
        files = out
    }

    @ObservationIgnored private var lastDuplicateLog: FileItem.ID?

    private nonisolated static func loadTrash(roots: [URL]?) -> (items: [FileItem], errors: [String]) {
        let listing = roots.map(TrashDiagnostics.listing(roots:)) ?? TrashDiagnostics.listing()
        let keys = Set(FileItem.prefetchKeys)
        var items: [FileItem] = []
        var errors = listing.errors
        // Finder always returns the system-wide Trash, never a restricted set of roots.
        let needsFinder = roots == nil && !errors.isEmpty
        var seenPaths = Set<String>()
        for url in listing.urls {
            guard seenPaths.insert(url.standardizedFileURL.path).inserted else { continue }
            do {
                items.append(FileItem(url: url, resourceValues: try url.resourceValues(forKeys: keys)))
            } catch {
                errors.append(localized("Could not read %@: %@", url.path, error.localizedDescription))
            }
        }
        // Finder can access Trash folders that need Automation permission instead
        // of direct disk access, but its list can omit an entire external volume.
        if needsFinder {
            for item in loadTrashViaFinder() where FileManager.default.fileExists(atPath: item.url.path) {
                if seenPaths.insert(item.url.standardizedFileURL.path).inserted {
                    items.append(item)
                }
            }
        }
        return (items, errors)
    }

    /// Off-actor Trash enumeration via Finder AppleScript. Validates each
    /// returned path is a real file URL pointing at a still-existing item
    /// before constructing a `FileItem`. Returns an empty array on failure.
    ///
    /// Caches the last result keyed by `~/.Trash`'s `contentModificationDate`.
    /// `loadFiles()` is invoked on every cross-tab `.filesDidChange`
    /// notification, including ops on directories that have nothing to do
    /// with Trash; without this cache each one would spawn a Finder
    /// AppleScript round-trip (50\u2013500ms typical, can be seconds).
    private nonisolated static func loadTrashViaFinder() -> [FileItem] {
        let trashURL = FileManager.default
            .homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        let mtime = (try? trashURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let cached = TrashCache.shared.get(mtime: mtime) {
            return cached
        }

        let script = """
            tell application "Finder"
                set trashItems to items of trash
                set pathList to {}
                repeat with anItem in trashItems
                    set end of pathList to POSIX path of (anItem as alias)
                end repeat
                return pathList
            end tell
            """
        guard let appleScript = NSAppleScript(source: script) else { return [] }
        var error: NSDictionary?
        let result = appleScript.executeAndReturnError(&error)
        guard error == nil else {
            print("[Seeker] Failed to list trash via Finder: \(error!)")
            return []
        }

        let fm = FileManager.default
        let count = result.numberOfItems
        guard count > 0 else {
            TrashCache.shared.set([], mtime: mtime)
            return []
        }

        let keys = FileItem.prefetchKeys
        let keySet = Set(keys)
        var items: [FileItem] = []
        items.reserveCapacity(count)
        for i in 1...count {
            guard let pathDesc = result.atIndex(i),
                  let path = pathDesc.stringValue else { continue }
            let url = URL(fileURLWithPath: path)
            guard url.isFileURL,
                  fm.fileExists(atPath: url.path) else { continue }
            let rv = (try? url.resourceValues(forKeys: keySet)) ?? URLResourceValues()
            items.append(FileItem(url: url, resourceValues: rv))
        }
        TrashCache.shared.set(items, mtime: mtime)
        return items
    }

    /// Re-sort the in-memory listing using the current `sortOrder` /
    /// `sortAscending` without re-enumerating the directory. Cheap O(n log n)
    /// in-memory work — safe to call on every sort-header click, unlike
    /// `loadFiles()` which would re-run `contentsOfDirectory` + per-file
    /// resource fetches.
    func resort() {
        sortTask?.cancel()
        let items = allFiles
        let children = childrenByParentID
        let order = sortOrder
        let ascending = sortAscending
        let revision = listingRevision
        let token = currentLoadToken
        sortTask = Task { [weak self] in
            do {
                let (sorted, sortedChildren) = try await BackgroundWork.run {
                    let sorted = try Self.sortItems(items, order: order, ascending: ascending)
                    var sortedChildren: [FileItem.ID: [FileItem]] = [:]
                    for (id, files) in children {
                        sortedChildren[id] = try Self.sortItems(files, order: order, ascending: ascending)
                    }
                    return (sorted, sortedChildren)
                }
                guard let self, !Task.isCancelled, self.currentLoadToken == token else { return }
                guard self.listingRevision == revision else {
                    self.resort()
                    return
                }
                self.allFiles = sorted
                self.childrenByParentID = sortedChildren
                self.listingRevision &+= 1
                self.rebuildVisibleFiles()
                self.sortTask = nil
            } catch is CancellationError {
                return
            } catch {
                self?.showFileError(localized("Could not sort files: %@", error.localizedDescription))
            }
        }
    }

    private func sortedForCurrentOrder(_ items: [FileItem]) async throws -> [FileItem] {
        while true {
            try Task.checkCancellation()
            let order = sortOrder
            let ascending = sortAscending
            let sorted = try await BackgroundWork.run {
                try Self.sortItems(items, order: order, ascending: ascending)
            }
            if order == sortOrder, ascending == sortAscending { return sorted }
        }
    }

    nonisolated static func sortItems(
        _ items: [FileItem], order: SortOrder, ascending asc: Bool
    ) throws -> [FileItem] {
        try Task.checkCancellation()
        return try items.sorted { a, b in
            try Task.checkCancellation()
            // Directories first
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            switch order {
            case .name:
                let r = a.name.localizedStandardCompare(b.name)
                return asc ? r == .orderedAscending : r == .orderedDescending
            case .date:
                let dateA = a.modificationDate ?? Date.distantPast
                let dateB = b.modificationDate ?? Date.distantPast
                return asc ? dateA < dateB : dateA > dateB
            case .size:
                return asc ? a.fileSize < b.fileSize : a.fileSize > b.fileSize
            case .kind:
                let r = a.typeDescription.localizedStandardCompare(b.typeDescription)
                return asc ? r == .orderedAscending : r == .orderedDescending
            }
        }
    }

    /// Enumerate `folder` off-main using the same hidden-file and
    /// resource-key conventions as the main listing, then apply this view
    /// model's current sort. Used by context-menu actions (e.g. Auto
    /// Preview) so out-of-listing folders are ordered consistently with
    /// the visible pane.
    func sortedChildren(of folder: URL) async throws -> [FileItem] {
        let options: FileManager.DirectoryEnumerationOptions =
            showHiddenFiles ? [] : [.skipsHiddenFiles]
        let items = try await BackgroundWork.run {
            try Self.enumerate(url: folder.standardizedFileURL, options: options) ?? []
        }
        return try await sortedForCurrentOrder(items)
    }

    func goBack() {
        guard historyIndex > 0 else { return }
        historyIndex -= 1
        openLocation(pathHistory[historyIndex])
    }

    func goForward() {
        guard historyIndex < pathHistory.count - 1 else { return }
        historyIndex += 1
        openLocation(pathHistory[historyIndex])
    }

    func goUp() {
        guard canGoUp else { return }
        let parent = currentURL.path == "/" ? ComputerLocation.url : currentURL.deletingLastPathComponent()
        navigateTo(parent)
    }

    func openItem(_ item: FileItem) {
        // Packages (.app, .bundle, etc.) should be opened by the system, not navigated into
        if item.isPackage {
            NSWorkspace.shared.open(item.url)
            return
        }
        // Resolve symlinks to get the real path for directory check
        let resolvedURL = item.url.resolvingSymlinksInPath()
        let isDir = item.isDirectory || {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: resolvedURL.path, isDirectory: &isDirectory) && isDirectory.boolValue
        }()
        if isDir {
            navigateTo(item.url)
        } else if canDecompress(item) {
            decompressAndOpen(item)
        } else {
            NSWorkspace.shared.open(item.url)
        }
    }

    var canGoBack: Bool { historyIndex > 0 }
    var canGoForward: Bool { historyIndex < pathHistory.count - 1 }
    var canGoUp: Bool { !ComputerLocation.isRoot(currentURL) }

    var tabTitle: String {
        ComputerLocation.title(for: currentURL)
    }

    var pathComponents: [(String, URL)] {
        if let cached = _cachedPathComponents { return cached }
        var components: [(String, URL)] = []
        var url = currentURL
        while url.path != "/" {
            if ComputerLocation.isRoot(url) {
                components.append((ComputerLocation.name, ComputerLocation.url))
                components.reverse()
                _cachedPathComponents = components
                return components
            }
            components.append((url.lastPathComponent, url))
            url = url.deletingLastPathComponent()
        }
        components.append((ComputerLocation.title(for: url), url))
        components.append((ComputerLocation.name, ComputerLocation.url))
        components.reverse()
        _cachedPathComponents = components
        return components
    }
    private var _cachedPathComponents: [(String, URL)]?

    // MARK: - File Operations

    func createNewFolder() {
        let baseName = "untitled folder"
        var name = baseName
        var counter = 1
        let fm = FileManager.default

        while fm.fileExists(atPath: currentURL.appendingPathComponent(name).path) {
            counter += 1
            name = "\(baseName) \(counter)"
        }

        let newURL = currentURL.appendingPathComponent(name)
        do {
            try fm.createDirectory(at: newURL, withIntermediateDirectories: false)
            undoStack.append(.create(url: newURL))
            // Select and open the rename editor once the async loadFiles()
            // returns and the new folder is actually in `files`. Setting
            // selection/renamingFile synchronously here races the reload
            // and leaves the row without focus.
            pendingSelectionURL = newURL
            pendingRenameOnSelect = true
            loadFiles()
            notifyFilesChanged()
        } catch {
            showFileError(localized("Could not create folder: %@", error.localizedDescription))
        }
    }

    func createNewFile() {
        let baseName = "untitled"
        let ext = "txt"
        var name = "\(baseName).\(ext)"
        var counter = 1
        let fm = FileManager.default

        while fm.fileExists(atPath: currentURL.appendingPathComponent(name).path) {
            counter += 1
            name = "\(baseName) \(counter).\(ext)"
        }

        let newURL = currentURL.appendingPathComponent(name)
        do {
            try Data().write(to: newURL)
            undoStack.append(.create(url: newURL))
            pendingSelectionURL = newURL
            pendingRenameOnSelect = true
            loadFiles()
            notifyFilesChanged()
        } catch {
            showFileError(localized("Could not create file: %@", error.localizedDescription))
        }
    }

    func beginRename(_ item: FileItem) {
        renamingFile = item
        renameText = item.name
    }

    func commitRename() {
        guard let item = renamingFile, !renameText.isEmpty, renameText != item.name else {
            renamingFile = nil
            return
        }

        // Reject names that would escape the current directory or contain
        // path separators / NUL. Prevents accidental path traversal via rename.
        if renameText == "." || renameText == ".."
            || renameText.contains("/")
            || renameText.contains("\0") {
            showFileError(localized("Invalid file name."))
            renamingFile = nil
            return
        }

        let parent = item.url.deletingLastPathComponent()
        let newURL = parent.appendingPathComponent(renameText)

        // Ensure the resolved path stays inside the parent directory.
        let parentPath = parent.standardizedFileURL.path
        let newParentPath = newURL.standardizedFileURL.deletingLastPathComponent().path
        guard newParentPath == parentPath else {
            showFileError(localized("Invalid file name."))
            renamingFile = nil
            return
        }

        // Refuse to silently overwrite an existing file.
        if FileManager.default.fileExists(atPath: newURL.path) {
            showFileError(localized("A file named '%@' already exists.", renameText))
            renamingFile = nil
            return
        }

        do {
            try FileManager.default.moveItem(at: item.url, to: newURL)
            undoStack.append(.rename(oldURL: item.url, newURL: newURL))
            renamingFile = nil
            loadFiles()
            notifyFilesChanged()
            let renamed = FileItem(url: newURL)
            selectionAnchor = renamed
            selectedFileIDs = [renamed.id]
        } catch {
            showFileError(localized("Could not rename: %@", error.localizedDescription))
            renamingFile = nil
        }
    }

    func cancelRename() {
        renamingFile = nil
        renameText = ""
    }

    func copySelected() {
        let urls = effectiveSelection.map(\.url)
        guard !urls.isEmpty else { return }
        Self.clipboard = urls
        Self.clipboardIsCut = false

        // Also put on system pasteboard
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
    }

    func cutSelected() {
        let urls = effectiveSelection.map(\.url)
        guard !urls.isEmpty else { return }
        Self.clipboard = urls
        Self.clipboardIsCut = true

        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
    }

    func paste() {
        pasteFiles(forceMove: false)
    }

    /// Paste as move (Cmd+Option+V Finder-style)
    func pasteMoving() {
        pasteFiles(forceMove: true)
    }

    private var clipboardURLs: [URL] {
        if !Self.clipboard.isEmpty { return Self.clipboard }
        return NSPasteboard.general.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
    }

    var canPasteSymbolicLink: Bool {
        let urls = clipboardURLs
        return fileMutationStatus == nil && !Self.clipboardIsCut
            && urls.count == 1 && urls[0].isFileURL && currentURL.isFileURL
    }

    func pasteSymbolicLink() {
        guard canPasteSymbolicLink, let source = clipboardURLs.first else {
            showFileError(localized("Copy a single file or folder before creating a symbolic link."))
            return
        }
        let destination = pasteDestination()
        let link = Self.uniqueDestination(for: source, in: destination)
        do {
            // Verify the copied entry still exists without following an existing symlink.
            _ = try FileManager.default.attributesOfItem(atPath: source.path)
            try FileManager.default.createSymbolicLink(atPath: link.path,
                                                       withDestinationPath: source.path)
            undoStack.append(.create(url: link))
            if destination.standardizedFileURL == currentURL.standardizedFileURL {
                pendingSelectionURL = link
            }
            loadFiles()
            notifyDirectoriesChanged(sourceURLs: [link])
        } catch {
            showFileError(localized("Could not create symbolic link: %@", error.localizedDescription))
        }
    }

    /// Directory that a paste should drop into. When a single item is
    /// selected the target follows the selection so pasting feels natural
    /// in the expandable list/tree view:
    ///   - a selected folder → paste *into* that folder
    ///   - a selected file   → paste into the folder that contains it
    /// Any other case (no selection, or a multi-selection spanning
    /// different folders) falls back to the pane's current directory.
    private func pasteDestination() -> URL {
        let selection = effectiveSelection
        guard selection.count == 1, let item = selection.first else {
            return currentURL
        }
        if item.isDirectory && !item.isPackage {
            return item.url
        }
        return item.url.deletingLastPathComponent()
    }

    private func pasteFiles(forceMove: Bool) {
        let urls = clipboardURLs
        guard !urls.isEmpty else { return }

        let shouldMove = forceMove || Self.clipboardIsCut
        var dest = pasteDestination()

        // Never drop items into themselves or one of their own descendants
        // (e.g. folder A is on the clipboard *and* selected). That's an
        // invalid move and a pathological copy, so fall back to the pane's
        // current directory.
        let standardizedDest = dest.standardizedFileURL
        let landsInSource = urls.contains { src in
            let s = src.standardizedFileURL
            return standardizedDest == s || standardizedDest.path.hasPrefix(s.path + "/")
        }
        if landsInSource {
            dest = currentURL
        }

        if shouldMove {
            Self.clipboard = []
            Self.clipboardIsCut = false
        }
        transferFiles(sources: urls, to: dest, isMove: shouldMove)
    }

    func transferFiles(sources: [URL], to destination: URL, isMove: Bool) {
        let completion: @MainActor (FileOperation) -> Void = { [weak self] op in
            self?.finishFileTransfer(op, sources: sources, destination: destination, isMove: isMove)
        }
        if isMove {
            FileOperationManager.shared.startMove(sources: sources, to: destination, onComplete: completion)
        } else {
            FileOperationManager.shared.startCopy(sources: sources, to: destination, onComplete: completion)
        }
    }

    private func finishFileTransfer(_ operation: FileOperation, sources: [URL], destination: URL, isMove: Bool) {
        if !operation.completedDestinations.isEmpty {
            if isMove {
                let originals = Array(operation.sourceURLs.prefix(operation.completedDestinations.count))
                undoStack.append(.move(originalURLs: originals, destinationURLs: operation.completedDestinations))
            } else {
                undoStack.append(.copy(destinationURLs: operation.completedDestinations))
            }
        }
        loadFiles()
        notifyDirectoriesChanged(sourceURLs: sources + operation.completedDestinations, directories: [destination])
    }

    static func sourcesForDrop(_ sources: [URL], to destination: URL, copyInPlace: Bool) -> [URL] {
        guard !copyInPlace else { return sources }
        let directory = destination.standardizedFileURL.resolvingSymlinksInPath().path
        return sources.filter {
            $0.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path != directory
        }
    }

    @discardableResult
    func dropFiles(sources: [URL], to destination: URL, isMove: Bool, copyInPlace: Bool) -> Bool {
        let sources = Self.sourcesForDrop(sources, to: destination, copyInPlace: copyInPlace && !isMove)
        guard !sources.isEmpty else { return false }
        transferFiles(sources: sources, to: destination, isMove: isMove)
        return true
    }

    func receiveFileDrop(
        providers: [NSItemProvider], to destination: URL, isMove: Bool, copyInPlace: Bool
    ) {
        guard !providers.isEmpty, beginFileMutation(localized("Reading dropped files…")) else { return }
        Task {
            defer { fileMutationStatus = nil }
            var sources: [URL] = []
            do {
                for provider in providers {
                    let data: Data = try await withCheckedThrowingContinuation { continuation in
                        provider.loadDataRepresentation(forTypeIdentifier: "public.file-url") { data, error in
                            if let error {
                                continuation.resume(throwing: error)
                            } else if let data {
                                continuation.resume(returning: data)
                            } else {
                                continuation.resume(throwing: CocoaError(.fileReadCorruptFile))
                            }
                        }

                    }
                    guard let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL else {
                        throw CocoaError(.fileReadUnsupportedScheme)
                    }
                    sources.append(url)
                }
                dropFiles(sources: sources, to: destination, isMove: isMove, copyInPlace: copyInPlace)
            } catch {
                showFileError(localized("Could not read dropped files: %@", error.localizedDescription))
            }
        }
    }

    func receivePromisedFileDrop(_ receivers: [NSFilePromiseReceiver], to destination: URL) {
        guard beginFileMutation(localized("Receiving promised files…")) else { return }
        do {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("Seeker-FileDrop-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            FilePromiseImport.receive(receivers, into: directory) { [self] outcome in
                defer { fileMutationStatus = nil }
                if !outcome.errors.isEmpty {
                    showFileError(localized("Could not receive some dropped files:\n") + outcome.errors.joined(separator: "\n"))
                }
                // File promises always import copies. Reuse conflict handling and
                // Undo, keeping staging alive until the queued transfer finishes.
                if !outcome.urls.isEmpty {
                    let completion: @MainActor (FileOperation) -> Void = { [self] op in
                        finishFileTransfer(op, sources: outcome.urls, destination: destination, isMove: false)
                    }
                    if FileOperationManager.shared.startCopy(
                        sources: outcome.urls, to: destination,
                        onFinish: { [self] in removePromisedFileStaging(directory) },
                        onComplete: completion
                    ) != nil {
                        return
                    }
                }
                removePromisedFileStaging(directory)
            }
        } catch {
            fileMutationStatus = nil
            showFileError(localized("Could not receive dropped files: %@", error.localizedDescription))
        }
    }

    private func removePromisedFileStaging(_ directory: URL) {
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    try FileManager.default.removeItem(at: directory)
                }.value
            } catch {
                showFileError(localized("Could not remove received-file staging: %@", error.localizedDescription))
            }
        }
    }

    func trashSelected() {
        let items = effectiveSelection
        guard !items.isEmpty else { return }
        guard beginFileMutation(localized("Moving to Trash…")) else { return }
        let origin = currentURL
        let selectedIDs = selectedFileIDs
        let urls = items.map(\.url)
        let trashService = self.trashService

        // Determine which file should be selected after deletion: prefer the
        // next surviving sibling (after the last trashed item), otherwise the
        // previous surviving sibling (before the first trashed item).
        let trashedIDs = Set(items.map(\.id))
        let nextNeighborURL: URL? = {
            guard let lastIdx = files.lastIndex(where: { trashedIDs.contains($0.id) }) else {
                return nil
            }
            if let next = files[(lastIdx + 1)...].first(where: { !trashedIDs.contains($0.id) }) {
                return next.url
            }
            guard let firstIdx = files.firstIndex(where: { trashedIDs.contains($0.id) }) else {
                return nil
            }
            if let prev = files[..<firstIdx].last(where: { !trashedIDs.contains($0.id) }) {
                return prev.url
            }
            return nil
        }()

        Task {
            defer { fileMutationStatus = nil }
            let result = await Task.detached(priority: .userInitiated) {
                var originals: [URL] = []
                var trashed: [URL] = []
                var failure: String?
                for url in urls {
                    do {
                        let trashURL = try trashService.trash(url)
                        originals.append(url)
                        trashed.append(trashURL)
                    } catch {
                        failure = localized("Could not move to Trash: %@", error.localizedDescription)
                        break
                    }
                }
                return (originals, trashed, failure)
            }.value
            if !result.0.isEmpty && result.0.count == result.1.count {
                undoStack.append(.trash(originalURLs: result.0, trashURLs: result.1))
            }
            finishFileMutation(origin: origin, selection: selectedIDs, neighbor: nextNeighborURL, sources: urls)
            if let error = result.2 { showFileError(error) }
        }
    }

    func restoreSelectedFromTrash(to fallbackDirectory: URL? = nil) {
        guard canRestoreFromTrash, beginFileMutation(localized("Restoring from Trash…")) else { return }
        let origin = currentURL
        let selectedIDs = selectedFileIDs
        let urls = effectiveSelection.map(\.url)
        let trashService = self.trashService
        Task {
            defer { fileMutationStatus = nil }
            do {
                let unknown = try await BackgroundWork.run {
                    try urls.filter { try trashService.originalURL(for: $0) == nil }
                }
                var directory = fallbackDirectory
                if !unknown.isEmpty && directory == nil {
                    let panel = NSOpenPanel()
                    panel.title = localized("Restore from Trash")
                    panel.message = localized("The original location of %@ item(s) is unknown. Choose a folder for those items. Other selected items will return to their original locations.", unknown.count)
                    panel.prompt = localized("Restore")
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.canCreateDirectories = true
                    panel.allowsMultipleSelection = false
                    guard panel.runModal() == .OK, let selected = panel.url else { return }
                    directory = selected
                }
                let chosenDirectory = directory
                let unknownURLs = Set(unknown)
                let result = await Task.detached(priority: .userInitiated) {
                    var restored: [URL] = []
                    var errors: [String] = []
                    for url in urls {
                        do {
                            let destination = unknownURLs.contains(url)
                                ? chosenDirectory?.appendingPathComponent(url.lastPathComponent) : nil
                            restored.append(try trashService.restore(url, to: destination))
                        } catch {
                            errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                        }
                    }
                    return (restored, errors)
                }.value
                finishFileMutation(origin: origin, selection: selectedIDs, neighbor: nil,
                                   sources: urls + result.0)
                if !result.1.isEmpty {
                    showFileError(localized("Some items could not be restored:\n") + result.1.joined(separator: "\n"))
                }
            } catch {
                showFileError(localized("Could not restore from Trash: %@", error.localizedDescription))
            }
        }
    }

    /// Permanently deletes the effective selection, bypassing the Trash.
    /// This cannot be undone, so it always asks for confirmation first.
    func deleteSelectedPermanently() {
        let items = effectiveSelection
        guard !items.isEmpty else { return }
        guard fileMutationStatus == nil else { NSSound.beep(); return }

        let alert = NSAlert()
        if items.count == 1 {
            alert.messageText = localized("Permanently delete “%@”?", items[0].name)
        } else {
            alert.messageText = localized("Permanently delete %@ items?", items.count)
        }
        alert.informativeText = localized("%@ will be deleted immediately. You can't undo this action.", localized(items.count == 1 ? "This item" : "These items"))
        alert.alertStyle = .critical
        alert.addButton(withTitle: localized("Delete"))
        alert.addButton(withTitle: localized("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard beginFileMutation(localized("Deleting…")) else { return }
        let origin = currentURL
        let selectedIDs = selectedFileIDs
        let urls = items.map(\.url)

        // Pick the file to select afterwards (same logic as trashSelected).
        let deletedIDs = Set(items.map(\.id))
        let nextNeighborURL: URL? = {
            guard let lastIdx = files.lastIndex(where: { deletedIDs.contains($0.id) }) else { return nil }
            if let next = files[(lastIdx + 1)...].first(where: { !deletedIDs.contains($0.id) }) {
                return next.url
            }
            guard let firstIdx = files.firstIndex(where: { deletedIDs.contains($0.id) }) else { return nil }
            if let prev = files[..<firstIdx].last(where: { !deletedIDs.contains($0.id) }) {
                return prev.url
            }
            return nil
        }()

        Task {
            defer { fileMutationStatus = nil }
            let failure = await Task.detached(priority: .userInitiated) { () -> String? in
                for url in urls {
                    do {
                        try FileManager.default.removeItem(at: url)
                    } catch {
                        return localized("Could not delete: %@", error.localizedDescription)
                    }
                }
                return nil
            }.value
            finishFileMutation(origin: origin, selection: selectedIDs, neighbor: nextNeighborURL, sources: urls)
            if let failure { showFileError(failure) }
        }
    }

    func clearApplicationAttributes(_ items: [FileItem]) {
        guard ApplicationAttributes.canClear(items) else {
            showFileError(ApplicationAttributes.Failure.invalidSelection.localizedDescription)
            return
        }
        guard fileMutationStatus == nil else { NSSound.beep(); return }
        let urls = items.map(\.url).sorted { $0.path < $1.path }
        let alert = NSAlert()
        alert.messageText = localized("Clear all extended attributes from %@?", localized(urls.count == 1 ? "this application" : "these applications"))
        alert.informativeText = """
        This runs the equivalent of sudo xattr -cr -s on only the applications below. It recursively removes ALL extended attributes, including quarantine metadata, Finder tags, and custom metadata. Symbolic-link targets are not followed.

        Removing quarantine can bypass macOS downloaded-app checks. Continue only if you trust these applications. This cannot be undone. macOS will ask for administrator authorization.

        \(urls.map(\.path).joined(separator: "\n"))
        """
        alert.alertStyle = .warning
        alert.addButton(withTitle: localized("Cancel"))
        alert.addButton(withTitle: localized("Clear Attributes"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        guard beginFileMutation(localized("Clearing application attributes…")) else { return }
        Task {
            defer { fileMutationStatus = nil }
            do {
                let outcome = try await Task.detached(priority: .userInitiated) {
                    try ApplicationAttributes.clear(urls)
                }.value
                if outcome == .cleared {
                    loadFiles()
                    notifyDirectoriesChanged(sourceURLs: urls)
                }
            } catch {
                loadFiles()
                notifyDirectoriesChanged(sourceURLs: urls)
                showFileError(error.localizedDescription)
            }
        }
    }

    private func beginFileMutation(_ status: String) -> Bool {
        guard fileMutationStatus == nil else {
            NSSound.beep()
            return false
        }
        fileMutationStatus = status
        return true
    }

    private func finishFileMutation(
        origin: URL, selection: Set<FileItem.ID>, neighbor: URL?, sources: [URL]
    ) {
        if currentURL == origin, selectedFileIDs == selection {
            selectionAnchor = nil
            selectedFileIDs = []
            if let neighbor {
                pendingSelectionURL = neighbor
            }
        }
        loadFiles()
        notifyDirectoriesChanged(sourceURLs: sources)
    }

    func moveSelectedTo(destination: URL) {
        let items = effectiveSelection
        guard !items.isEmpty else { return }
        let sources = items.map(\.url)
        transferFiles(sources: sources, to: destination, isMove: true)
    }

    // MARK: - Undo

    func undo() {
        guard canPerformUndo else { NSSound.beep(); return }
        guard let action = undoStack.popLast() else { return }
        fileMutationStatus = localized("Undoing…")
        let trashService = self.trashService
        Task {
            defer { fileMutationStatus = nil }
            let result = await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                var errors: [String] = []
                var affected: [URL] = []
                func move(_ source: URL, to destination: URL) {
                    affected.append(contentsOf: [source, destination])
                    do { try fm.moveItem(at: source, to: destination) }
                    catch { errors.append(error.localizedDescription) }
                }
                func trash(_ url: URL) {
                    affected.append(url)
                    do { _ = try trashService.trash(url) }
                    catch { errors.append(error.localizedDescription) }
                }
                switch action {
                case .trash(let originals, let trashURLs):
                    for (original, url) in zip(originals, trashURLs) {
                        affected.append(contentsOf: [url, original])
                        do { try trashService.restore(url, to: original) }
                        catch { errors.append(error.localizedDescription) }
                    }
                case .create(let url):
                    trash(url)
                case .rename(let oldURL, let newURL):
                    move(newURL, to: oldURL)
                case .copy(let destinations):
                    for url in destinations { trash(url) }
                case .move(let originals, let destinations):
                    for (original, destination) in zip(originals, destinations) { move(destination, to: original) }
                }
                return (errors, affected)
            }.value
            loadFiles()
            notifyDirectoriesChanged(sourceURLs: result.1)
            if !result.0.isEmpty {
                showFileError(localized("Undo failed: ") + result.0.joined(separator: "\n"))
            }
        }
    }

    // MARK: - Multi-Selection

    func selectAll() {
        guard !files.isEmpty else { return }
        selectedFileIDs = Set(files.map(\.id))
        selectionAnchor = files.first
    }

    func handleFileClick(_ file: FileItem, command: Bool, shift: Bool) {
        if shift, let anchor = selectionAnchor ?? selectedFile {
            // Shift-click: range select from anchor to clicked file.
            // O(1) via the maintained `fileIndex` map; the previous
            // `firstIndex(of:)` calls were O(n) and combined with
            // FileItem's old synthesized hashing this dominated
            // shift-click latency on large directories.
            guard let anchorIndex = fileIndex[anchor.id],
                  let clickIndex = fileIndex[file.id] else {
                selectionAnchor = file
                selectedFileIDs = [file.id]
                return
            }
            let range = min(anchorIndex, clickIndex)...max(anchorIndex, clickIndex)
            selectedFileIDs = Set(files[range].map(\.id))
            // Keep anchor for next shift-click
        } else if command {
            // Cmd-click: toggle individual file in selection
            if selectedFileIDs.isEmpty, let current = selectedFile {
                selectedFileIDs = [current.id]
            }
            if selectedFileIDs.contains(file.id) {
                selectedFileIDs.remove(file.id)
                // Pick any remaining selected item as the new anchor.
                // Walk the selection set (typically small) instead of
                // scanning `files` (potentially huge).
                if let nextID = selectedFileIDs.first,
                   let i = fileIndex[nextID] {
                    selectionAnchor = files[i]
                } else {
                    selectionAnchor = nil
                }
            } else {
                selectedFileIDs.insert(file.id)
                selectionAnchor = file
            }
        } else {
            // Plain click: single select
            selectionAnchor = file
            selectedFileIDs = [file.id]
        }
    }

    // MARK: - Helpers

    var effectiveSelection: [FileItem] {
        if !selectedFileIDs.isEmpty {
            return Array(selectedFiles)
        } else if let single = selectedFile {
            return [single]
        }
        return []
    }

    /// True when at least one file is selected (multi-selection set is
    /// non-empty, or there's a single focused selection). Toolbar
    /// predicates read this every body invocation, so it avoids the
    /// `effectiveSelection` array allocation.
    var hasSelection: Bool {
        !selectedFileIDs.isEmpty || selectedFile != nil
    }

    var canOpenSimilarImageSearch: Bool {
        selectedFileIDs.count == 1 && selectedFile?.isImage == true
    }

    /// O(1) for the selection-empty case, otherwise scans the cached
    /// `selectedFiles` set. Toolbar predicates read this every body
    /// invocation so it intentionally avoids the `Array(selectedFiles)`
    /// allocation that `effectiveSelection` does.
    var hasEditableImageSelection: Bool {
        if !selectedFileIDs.isEmpty {
            return selectedFiles.contains(where: \.isEditableImage)
        }
        return selectedFile?.isEditableImage ?? false
    }

    /// True if any item in the effective selection is either an editable
    /// image or an audio/video file with a writable tag format.
    var hasEditableMetadataSelection: Bool {
        if !selectedFileIDs.isEmpty {
            return selectedFiles.contains(where: \.isEditableMetadata)
        }
        return selectedFile?.isEditableMetadata ?? false
    }

    var canPaste: Bool {
        !Self.clipboard.isEmpty ||
        NSPasteboard.general.readObjects(forClasses: [NSURL.self]) as? [URL] != nil
    }

    private nonisolated static func uniqueDestination(for source: URL, in directory: URL, suffix: String = "") -> URL {
        let fm = FileManager.default
        let name = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension

        var candidate: URL
        if ext.isEmpty {
            candidate = directory.appendingPathComponent(name + suffix)
        } else {
            candidate = directory.appendingPathComponent(name + suffix + "." + ext)
        }

        var counter = 1
        var info = stat()
        while fm.fileExists(atPath: candidate.path) || lstat(candidate.path, &info) == 0 {
            counter += 1
            let numberedName = ext.isEmpty
                ? "\(name)\(suffix) \(counter)"
                : "\(name)\(suffix) \(counter).\(ext)"
            candidate = directory.appendingPathComponent(numberedName)
        }
        return candidate
    }

    // MARK: - Compress / Decompress

    private nonisolated static func runDitto(arguments: [String]) -> (status: Int32, error: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        let errPipe = Pipe()
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (process.terminationStatus, errMsg)
    }

    func dumpNCMFiles(_ files: [FileItem]) {
        let ncmFiles = files.filter(\.isNCMFile)
        guard !ncmFiles.isEmpty else { return }
        let urls = ncmFiles.map(\.url)
        Task.detached(priority: .userInitiated) {
            let errors = await Self.runNCMDumps(urls: urls)
            await MainActor.run { [weak self] in
                self?.loadFiles()
                self?.notifyFilesChanged()
                if !errors.isEmpty {
                    self?.showFileError(localized("NCM dump failed:\n%@", errors.joined(separator: "\n")))
                }
            }
        }
    }

    func dumpNCMFilesInFolder(_ folder: FileItem) {
        guard folder.isDirectory else { return }
        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            guard let enumerator = fm.enumerator(
                at: folder.url,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { return }
            var urls: [URL] = []
            while let next = enumerator.nextObject() {
                if let fileURL = next as? URL,
                   fileURL.pathExtension.lowercased() == "ncm" {
                    urls.append(fileURL)
                }
            }
            let total = urls.count
            let errors = await Self.runNCMDumps(urls: urls)
            let okCount = total - errors.count
            await MainActor.run { [weak self] in
                self?.loadFiles()
                self?.notifyFilesChanged()
                if !errors.isEmpty {
                    self?.showFileError(localized("NCM dump failed (%@ ok, %@ failed):\n%@", okCount, errors.count, errors.joined(separator: "\n")))
                }
            }
        }
    }

    /// Run NCM dumps in parallel, bounded by the active CPU count. Each dump
    /// is CPU-bound (RC4-like keystream + AES key unwrap) and trivially
    /// parallelizable across files.
    private nonisolated static func runNCMDumps(urls: [URL]) async -> [String] {
        guard !urls.isEmpty else { return [] }
        let concurrency = max(2, min(urls.count, ProcessInfo.processInfo.activeProcessorCount))
        return await withTaskGroup(of: String?.self) { group in
            var iter = urls.makeIterator()
            // Prime the pool.
            for _ in 0..<concurrency {
                guard let url = iter.next() else { break }
                group.addTask { Self.dumpOne(url) }
            }
            var errors: [String] = []
            // As each task completes, enqueue the next.
            for await result in group {
                if let err = result { errors.append(err) }
                if let url = iter.next() {
                    group.addTask { Self.dumpOne(url) }
                }
            }
            return errors
        }
    }

    private nonisolated static func dumpOne(_ url: URL) -> String? {
        do {
            var crypt = try NCMCrypt(path: url.path)
            try crypt.dump(outputDir: url.deletingLastPathComponent().path)
            crypt.fixMetadata()
            return nil
        } catch {
            return "\(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    func compressSelected() {
        let items = effectiveSelection
        guard !items.isEmpty else { return }
        guard beginFileMutation(localized("Compressing…")) else { return }
        let urls = items.map(\.url)
        let dir = currentURL

        let archiveName: String
        if urls.count == 1 {
            archiveName = urls[0].deletingPathExtension().lastPathComponent + ".zip"
        } else {
            archiveName = "Archive.zip"
        }

        Task {
            defer { fileMutationStatus = nil }
            let result = await Task.detached(priority: .userInitiated) {
                let dest = Self.uniqueDestination(for: dir.appendingPathComponent(archiveName), in: dir)
                let fm = FileManager.default
                var temporaryDirectory: URL?
                var failure: String?
                do {
                    let args: [String]
                    if urls.count > 1 {
                        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
                        temporaryDirectory = tmp
                        for url in urls {
                            try fm.copyItem(at: url, to: tmp.appendingPathComponent(url.lastPathComponent))
                        }
                        args = ["-c", "-k", "--sequesterRsrc", tmp.path, dest.path]
                    } else {
                        args = ["-c", "-k", "--sequesterRsrc", "--keepParent", urls[0].path, dest.path]
                    }
                    let archiveResult = Self.runDitto(arguments: args)
                    if archiveResult.status != 0 {
                        failure = localized("Compression failed: %@", archiveResult.error)
                    }
                } catch {
                    failure = localized("Compression failed: %@", error.localizedDescription)
                }
                if let temporaryDirectory {
                    do { try fm.removeItem(at: temporaryDirectory) }
                    catch {
                        let cleanupError = localized("Could not remove temporary archive files: %@", error.localizedDescription)
                        failure = failure.map { $0 + "\n" + cleanupError } ?? cleanupError
                    }
                }
                return (dest, failure)
            }.value
            loadFiles()
            notifyDirectoriesChanged(sourceURLs: [result.0])
            if let failure = result.1 { showFileError(failure) }
        }
    }

    func decompressFile(_ file: FileItem) {
        let sourcePath = file.url.path
        let folderName = file.url.deletingPathExtension().lastPathComponent
        let extractDir = Self.uniqueDestination(
            for: currentURL.appendingPathComponent(folderName),
            in: currentURL
        )

        DispatchQueue.global(qos: .userInitiated).async { [self] in
            do {
                try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
            } catch {
                DispatchQueue.main.async { [weak self] in
                    self?.showFileError(localized("Decompression failed: %@", error.localizedDescription))
                }
                return
            }
            let result = Self.runDitto(arguments: ["-x", "-k", sourcePath, extractDir.path])
            DispatchQueue.main.async { [weak self] in
                if result.status != 0 {
                    self?.showFileError(localized("Decompression failed: %@", result.error))
                }
                self?.loadFiles()
                self?.notifyFilesChanged()
            }
        }
    }

    private func decompressAndOpen(_ file: FileItem) {
        let sourcePath = file.url.path
        let folderName = file.url.deletingPathExtension().lastPathComponent
        let extractDir = Self.uniqueDestination(
            for: currentURL.appendingPathComponent(folderName),
            in: currentURL
        )

        DispatchQueue.global(qos: .userInitiated).async { [self] in
            do {
                try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
            } catch {
                DispatchQueue.main.async { [weak self] in
                    self?.showFileError(localized("Decompression failed: %@", error.localizedDescription))
                }
                return
            }
            let result = Self.runDitto(arguments: ["-x", "-k", sourcePath, extractDir.path])
            DispatchQueue.main.async { [weak self] in
                if result.status != 0 {
                    self?.showFileError(localized("Decompression failed: %@", result.error))
                } else {
                    self?.navigateTo(extractDir)
                }
                self?.loadFiles()
                self?.notifyFilesChanged()
            }
        }
    }

    private static let decompressableExtensions: Set<String> = ["zip", "cpgz", "cpio"]

    func canDecompress(_ file: FileItem) -> Bool {
        !file.isDirectory && Self.decompressableExtensions.contains(file.url.pathExtension.lowercased())
    }

    private func showFileError(_ message: String) {
        errorMessage = message
        showError = true
    }

    private func notifyFilesChanged() {
        // The affected directory's contents just changed; drop any cached
        // shallow scans so context-menu predicates (e.g. containsNCMFiles)
        // re-fetch on next access. Bounded by `NSCache` either way.
        FileItemCache.containsNCMByPath.removeObject(forKey: currentURL.path as NSString)
        NotificationCenter.default.post(
            name: .filesDidChange,
            object: self,
            userInfo: [Self.affectedDirKey: currentURL]
        )
    }

    /// Broadcast a `.filesDidChange` for each unique parent directory of
    /// `urls` plus `currentURL`. Used by operations whose source and
    /// destination directories differ (e.g. cross-pane Move / Cut+Paste)
    /// so the *source* pane refreshes too — `.filesDidChange` listeners
    /// are scoped per affected dir and would otherwise ignore a
    /// notification posted only against the destination.
    private func notifyDirectoriesChanged(sourceURLs: [URL], directories: [URL] = []) {
        var dirs = Set(([currentURL] + directories).map(\.standardizedFileURL))
        for url in sourceURLs {
            dirs.insert(url.deletingLastPathComponent().standardizedFileURL)
        }
        for dir in dirs {
            FileItemCache.containsNCMByPath.removeObject(forKey: dir.path as NSString)
            NotificationCenter.default.post(
                name: .filesDidChange,
                object: self,
                userInfo: [Self.affectedDirKey: dir]
            )
        }
    }

    /// Key used in `.filesDidChange` userInfo to scope reloads to tabs that
    /// are actually viewing the affected directory. Subscribers without
    /// this key (e.g. legacy posters) trigger a reload as before.
    nonisolated static let affectedDirKey = "affectedDir"
}

final class UncheckedSendableBox<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

/// Process-wide cache of the Trash listing, keyed by the directory's
/// `contentModificationDate`. Lock-protected so the nonisolated AppleScript
/// fallback can read/write it from any actor context.
final class TrashCache: @unchecked Sendable {
    static let shared = TrashCache()
    private let lock = NSLock()
    private var items: [FileItem] = []
    private var cachedMTime: Date?
    private var fetchedAt: Date = .distantPast
    /// Even if the directory mtime hasn't moved, refresh after this long.
    /// Guards against rare cases where Finder recategorises items without
    /// touching the directory's mtime (e.g. icon position writes).
    private let maxAge: TimeInterval = 30

    func invalidate() {
        lock.lock(); defer { lock.unlock() }
        items = []
        cachedMTime = nil
        fetchedAt = .distantPast
    }

    func get(mtime: Date?) -> [FileItem]? {
        lock.lock(); defer { lock.unlock() }
        guard cachedMTime == mtime else { return nil }
        guard Date().timeIntervalSince(fetchedAt) < maxAge else { return nil }
        return items
    }

    func set(_ items: [FileItem], mtime: Date?) {
        lock.lock(); defer { lock.unlock() }
        self.items = items
        self.cachedMTime = mtime
        self.fetchedAt = Date()
    }
}
