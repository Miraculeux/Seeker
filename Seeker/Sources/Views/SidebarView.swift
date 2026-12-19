import SwiftUI
import AppKit

struct SidebarView: View {
    @Environment(AppState.self) var appState
    @Environment(AppTheme.self) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @State private var sidebarItems = SidebarDefaults.defaultItems()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: theme.isExplorer ? 10 : 14) {
                    ForEach(SidebarSection.allCases, id: \.self) { section in
                        let sectionItems = sidebarItems.filter { $0.section == section }
                        if !sectionItems.isEmpty {
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Text(theme.isExplorer ? localized(section.rawValue) : localized(section.rawValue).uppercased())
                                        .font(.system(size: theme.isExplorer ? 11 : 9, weight: .bold, design: .rounded))
                                        .foregroundColor(.secondary.opacity(0.5))
                                        .tracking(0.5)
                                    Spacer()
                                    if section == .favorites {
                                        Button {
                                            promptAddFavorite()
                                        } label: {
                                            Image(systemName: "plus")
                                                .font(.system(size: 9, weight: .bold))
                                                .foregroundColor(.secondary.opacity(0.6))
                                        }
                                        .buttonStyle(.plain)
                                        .help(localized("Add Folder to Favorites…"))
                                    }
                                }
                                .padding(.horizontal, theme.isExplorer ? 12 : 14)
                                .padding(.bottom, 4)

                                ForEach(sectionItems) { item in
                                    SidebarRow(item: item)
                                        .padding(.horizontal, theme.isExplorer ? 5 : 6)
                                }
                            }
                            .if(section == .favorites) { view in
                                view.onDrop(of: [.fileURL], isTargeted: nil) { providers in
                                    handleFavoritesDrop(providers: providers)
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 10)
            }
        }
        .frame(maxHeight: .infinity)
        .background(sidebarBackground)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            sidebarItems = SidebarDefaults.defaultItems()
            // Refresh any tab viewing /Volumes so the new disk appears
            for pane in [appState.leftPane, appState.rightPane] {
                for tab in pane.tabs where ComputerLocation.isRoot(tab.currentURL) {
                    tab.loadFiles()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .favoritesChanged)) { _ in
            sidebarItems = SidebarDefaults.defaultItems()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { notification in
            // Immediately remove the ejected volume to avoid race with filesystem
            if let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
                sidebarItems.removeAll { $0.url.standardizedFileURL == volumeURL.standardizedFileURL }

                // Navigate panes away from the ejected volume, and refresh any viewing /Volumes
                let home = FileManager.default.homeDirectoryForCurrentUser
                let volumePath = volumeURL.standardizedFileURL.path
                for pane in [appState.leftPane, appState.rightPane] {
                    for tab in pane.tabs {
                        let tabPath = tab.currentURL.standardizedFileURL
                        if tabPath.path.hasPrefix(volumePath) {
                            tab.navigateTo(home)
                        } else if ComputerLocation.isRoot(tabPath) {
                            tab.loadFiles()
                        }
                    }
                }
            }
            // Single re-enumeration; the previous code did this twice (once
            // immediately, once after a 0.5s `asyncAfter` sleep poll).
            sidebarItems = SidebarDefaults.defaultItems()
        }
    }

    @ViewBuilder
    private var sidebarBackground: some View {
        if theme.isExplorer {
            ThemePalette(style: theme.interfaceStyle, colorScheme: colorScheme).chromeBackground
        } else {
            Rectangle().fill(.ultraThinMaterial)
        }
    }

    // MARK: - Favorites helpers

    private func promptAddFavorite() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = localized("Add to Favorites")
        panel.message = localized("Choose folders to add to your favorites")
        if panel.runModal() == .OK {
            for url in panel.urls {
                SettingsManager.shared.addFavorite(url)
            }
        }
    }

    private func handleFavoritesDrop(providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        for provider in providers {
            provider.loadDataRepresentation(forTypeIdentifier: "public.file-url") { data, _ in
                guard let data,
                      let url = URL(dataRepresentation: data, relativeTo: nil),
                      url.isFileURL else { return }
                DispatchQueue.main.async {
                    SettingsManager.shared.addFavorite(url)
                }
            }
        }
        return true
    }
}

// Lightweight conditional view modifier so the favorites section can opt
// into a drop target without forcing it on every section.
private extension View {
    @ViewBuilder
    func `if`<Transform: View>(_ condition: Bool, transform: (Self) -> Transform) -> some View {
        if condition { transform(self) } else { self }
    }
}

struct SidebarRow: View {
    let item: SidebarItem
    @Environment(AppState.self) var appState
    @State private var hovering = false
    @Environment(AppTheme.self) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var controlActiveState

    private var isActive: Bool {
        appState.activeExplorer.currentURL == item.url
    }

    var body: some View {
        Button {
            appState.navigateActivePane(to: item.url)
        } label: {
            HStack(spacing: 7) {
                nativeSidebarIcon
                    .foregroundStyle(
                        !theme.isExplorer && item.section == .favorites && controlActiveState != .inactive
                            ? Color.accentColor : Color(nsColor: .secondaryLabelColor)
                    )
                    .frame(width: 16, height: 16)
                Text(item.isTrash || (item.section == .favorites && !item.isUserFavorite)
                     ? localized(item.name) : item.name)
                    .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                    .foregroundColor(isActive ? .primary : (hovering ? .primary : .secondary.opacity(0.9)))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if item.isTrash && hovering {
                    Button {
                        emptyTrash()
                    } label: {
                        Image(systemName: "trash.slash.fill")
                            .font(.system(size: 9))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(localized("Empty Trash"))
                }
                if item.isEjectable && hovering {
                    Button {
                        ejectVolume(at: item.url)
                    } label: {
                        Image(systemName: "eject.fill")
                            .font(.system(size: 9))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(localized("Eject %@", item.name))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, theme.isExplorer ? 6 : 4)
            .background(
                RoundedRectangle(cornerRadius: theme.isExplorer ? 4 : 6, style: .continuous)
                    .fill(isActive
                        ? ThemePalette(style: theme.interfaceStyle, colorScheme: colorScheme).selection
                        : (hovering
                            ? ThemePalette(style: theme.interfaceStyle, colorScheme: colorScheme).hover
                            : Color.clear))
            )
            .overlay(alignment: .leading) {
                if theme.isExplorer && isActive {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(ThemePalette(style: theme.interfaceStyle, colorScheme: colorScheme).accent)
                        .frame(width: 3, height: 18)
                        .padding(.leading, 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeInOut(duration: 0.1), value: hovering)
        .animation(.easeInOut(duration: 0.1), value: isActive)
        .contextMenu {
            Button(localized("Open in New Tab")) {
                let pane = appState.activePane == .left ? appState.leftPane : appState.rightPane
                pane.addTab(url: item.url)
            }
            Button(localized("Show in Finder")) {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            }
            if item.isUserFavorite {
                Divider()
                Button(localized("Remove from Favorites")) {
                    SettingsManager.shared.removeFavorite(item.url)
                }
            }
        }
    }

    @ViewBuilder
    private var nativeSidebarIcon: some View {
        if item.icon == "pencil.and.ruler", let image = Self.nativeApplicationsIcon {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: item.icon)
                .symbolRenderingMode(.monochrome)
                .font(.system(size: 15, weight: .regular))
        }
    }

    // CoreTypes' other Sidebar*.icns assets use legacy artwork rather than
    // modern Finder outlines. Applications has no matching public SF Symbol.
    static let nativeApplicationsIcon: NSImage? = {
        let path = "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/SidebarApplicationsFolder.icns"
        guard let image = NSImage(contentsOfFile: path) else {
            NSLog("Seeker: Finder sidebar icon unavailable at %@; using pencil.and.ruler.", path)
            return nil
        }
        image.isTemplate = true
        return image
    }()

    private func ejectVolume(at url: URL) {
        let volumeName = url.lastPathComponent
        Task.detached {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: url)
            } catch {
                await MainActor.run {
                    let alert = NSAlert()
                    alert.messageText = localized("Couldn’t Eject “%@”", volumeName)
                    alert.informativeText = friendlyEjectErrorMessage(for: error, volumeName: volumeName)
                    alert.alertStyle = .warning
                    alert.runModal()
                }
            }
        }
    }

    /// Path-cached file icon for sidebar rows. SwiftUI re-evaluates the
    /// row body on every observable mutation in `appState` (active
    /// selection, hover, etc.); without caching, each row called into
    /// `NSWorkspace.icon(forFile:)` (a Launch Services round-trip) per
    /// redraw. `FileItemCache.iconByPath` is shared with the file list,
    /// so common locations (Documents, Downloads, …) hit the same
    /// entries already populated by the explorer.
    static func icon(for url: URL) -> NSImage {
        let key = url.path as NSString
        if let cached = FileItemCache.iconByPath.object(forKey: key) {
            return cached
        }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        FileItemCache.iconByPath.setObject(img, forKey: key)
        return img
    }

    /// Translates the cryptic `OSStatus` errors returned by
    /// `unmountAndEjectDevice` into actionable, user-facing messages.
    private func friendlyEjectErrorMessage(for error: Error, volumeName: String) -> String {
        let nsError = error as NSError
        switch nsError.code {
        case -47: // fBsyErr — file/volume is busy
            return localized("“%@” is in use. Quit any apps using files on the disk (including Terminal windows or Finder previews), then try again.", volumeName)
        case -49: // opWrErr — file open with write permission
            return localized("A file on “%@” is still open for writing. Save and close any documents stored on the disk, then try again.", volumeName)
        case -50: // paramErr
            return localized("The disk couldn’t be ejected because the request was invalid. Try again, or eject from Finder.")
        case -35: // nsvErr — no such volume
            return localized("“%@” is no longer available. It may have already been ejected.", volumeName)
        case -61: // wrPermErr
            return localized("Seeker doesn’t have permission to eject “%@”. Try ejecting it from Finder.", volumeName)
        default:
            return error.localizedDescription
        }
    }

    private func emptyTrash() {
        let alert = NSAlert()
        alert.messageText = localized("Empty Trash?")
        alert.informativeText = localized("All items in the Trash will be permanently deleted. This action cannot be undone.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: localized("Empty Trash"))
        alert.addButton(withTitle: localized("Force Empty"))
        alert.addButton(withTitle: localized("Cancel"))
        let response = alert.runModal()
        if response == .alertSecondButtonReturn {
            forceEmptyTrash()
            return
        }
        guard response == .alertFirstButtonReturn else { return }

        releasePreviewHandles()

        let script = """
            tell application "Finder"
                empty the trash
            end tell
            """
        if let appleScript = NSAppleScript(source: script) {
            var errorInfo: NSDictionary?
            let result = appleScript.executeAndReturnError(&errorInfo)
            if result.descriptorType == typeNull, let errorInfo = errorInfo,
               let errorMsg = errorInfo[NSAppleScript.errorMessage] as? String {
                let errAlert = NSAlert()
                errAlert.messageText = localized("Failed to Empty Trash")
                errAlert.informativeText = localized("%@\n\nForce Empty will try direct deletion and diagnose any items that still cannot be removed.", errorMsg)
                errAlert.alertStyle = .warning
                errAlert.addButton(withTitle: localized("Force Empty"))
                errAlert.addButton(withTitle: localized("Cancel"))
                if errAlert.runModal() == .alertFirstButtonReturn {
                    forceEmptyTrash()
                }
            } else {
                refreshTrashIfVisible()
            }
        }
    }

    private func forceEmptyTrash() {
        releasePreviewHandles()
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> (diagnostics: [TrashDiagnostic], errors: [String]) in
                let fileManager = FileManager.default
                let listing = TrashDiagnostics.listing()
                let diagnostics = listing.urls.compactMap { url -> TrashDiagnostic? in
                    do {
                        try fileManager.removeItem(at: url)
                        return nil
                    } catch {
                        return TrashDiagnostics.diagnose(url: url, error: error)
                    }
                }
                return (diagnostics, listing.errors)
            }.value

            refreshTrashIfVisible()
            if !result.diagnostics.isEmpty {
                showTrashDiagnostics(result.diagnostics)
            }
            if !result.errors.isEmpty {
                let alert = NSAlert()
                alert.messageText = localized("Some Trash folders could not be read")
                alert.informativeText = result.errors.joined(separator: "\n")
                alert.alertStyle = .warning
                alert.runModal()
            }
        }
    }

    private func releasePreviewHandles() {
        AppDelegate.shared?.quickLookPanel.close()
        AppDelegate.shared?.textPreviewPanel.close()
    }

    private func refreshTrashIfVisible() {
        let trashURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        if appState.activeExplorer.currentURL == trashURL {
            appState.activeExplorer.loadFiles()
        }
    }

    private func showTrashDiagnostics(_ diagnostics: [TrashDiagnostic]) {
        let shown = diagnostics.prefix(6).map(\.message)
        var message = shown.joined(separator: "\n\n")
        if diagnostics.count > shown.count {
            message += localized("\n\n…and %@ more item(s).", diagnostics.count - shown.count)
        }

        let alert = NSAlert()
        alert.messageText = localized("Trash Couldn’t Be Fully Emptied")
        alert.informativeText = message
        alert.alertStyle = .warning

        if diagnostics.contains(where: \.offersDiskUtility) {
            alert.addButton(withTitle: localized("Open Disk Utility"))
            alert.addButton(withTitle: localized("OK"))
            if alert.runModal() == .alertFirstButtonReturn {
                let diskUtility = URL(fileURLWithPath: "/System/Applications/Utilities/Disk Utility.app")
                NSWorkspace.shared.open(diskUtility)
            }
        } else if diagnostics.contains(where: \.offersFullDiskAccess) {
            alert.addButton(withTitle: localized("Open Full Disk Access"))
            alert.addButton(withTitle: localized("Cancel"))
            if alert.runModal() == .alertFirstButtonReturn,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                NSWorkspace.shared.open(url)
            }
        } else {
            alert.runModal()
        }
    }
}
