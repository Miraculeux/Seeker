import SwiftUI

// MARK: - Plain Text Preview Floating Panel (`[` / `]`)

/// A Finder-style floating panel that renders the beginning of *any* file
/// as plain text. Unlike Quick Look it never asks the system for a rich
/// preview — it just reads up to `SettingsManager.textPreviewByteLimit`
/// bytes and shows them, so binary files, unknown extensions, source code,
/// logs, etc. can all be inspected instantly.
///
/// Behaviour mirrors `QuickLookPanelController`: the panel floats above the
/// main window, and while it's visible the arrow keys move the main-window
/// selection and the panel auto-updates to the newly selected file.
@MainActor
class TextPreviewPanelController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var textView: NSTextView?
    private var scrollView: NSScrollView?
    private(set) var isVisible: Bool = false
    private var currentURL: URL?
    private var previewMessage: Preview?
    private var truncatedSizes: (total: String, shown: String)?
    private var loadTask: Task<Void, Never>?
    private var loadGeneration: UInt64 = 0

    // Overlay HUD (file name + byte info)
    private var overlayView: NSVisualEffectView?
    private var nameLabel: NSTextField?
    private var infoLabel: NSTextField?

    func togglePreview(for url: URL) {
        if let p = panel, p.isVisible {
            close()
        } else {
            show(url: url)
        }
    }

    func updatePreview(for url: URL) {
        guard isVisible, let p = panel, p.isVisible else { return }
        load(url: url)
    }

    func isTextViewFirstResponder(in window: NSWindow?) -> Bool {
        guard let panel, let textView, window === panel else { return false }
        return panel.firstResponder === textView
    }

    // MARK: Text loading

    struct Preview: Sendable {
        enum Content: Sendable {
            case file(String), empty, directory, openFailed(String), readFailed(String)
        }

        let content: Content
        let truncated: Bool
        let totalBytes: Int

        var text: String {
            switch content {
            case .file(let text): text
            case .empty: localized("[Empty file]")
            case .directory: localized("[This folder cannot be previewed as text]")
            case .openFailed(let name): localized("[Unable to open file: %@]", name)
            case .readFailed(let name): localized("[Unable to read file: %@]", name)
            }
        }
    }

    func refreshLanguage() {
        if let truncatedSizes {
            infoLabel?.stringValue = localized("%@ · Showing only the first %@", truncatedSizes.total, truncatedSizes.shown)
        }
        if let previewMessage { textView?.string = previewMessage.text }
    }

    /// Read up to the configured byte limit and decode into text. Returns
    /// the decoded string plus whether the file was truncated and the
    /// total file size in bytes.
    nonisolated static func loadText(from url: URL, limit: Int) throws -> Preview {
        try Task.checkCancellation()
        // Directories can't be read as text.
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            return Preview(content: .directory, truncated: false, totalBytes: 0)
        }

        try Task.checkCancellation()
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return Preview(content: .openFailed(url.lastPathComponent), truncated: false, totalBytes: 0)
        }
        defer { try? handle.close() }

        let totalBytes = (try? FileManager.default
            .attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        var data = Data()
        do {
            while data.count < limit {
                try Task.checkCancellation()
                guard let chunk = try handle.read(upToCount: min(64 * 1024, limit - data.count)),
                      !chunk.isEmpty else { break }
                data.append(chunk)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return Preview(content: .readFailed(url.lastPathComponent), truncated: false, totalBytes: totalBytes)
        }
        try Task.checkCancellation()
        let truncated = data.count < totalBytes
        return Preview(content: data.isEmpty ? .empty : .file(try Self.decode(data)),
                       truncated: truncated, totalBytes: totalBytes)
    }

    /// Decode raw bytes into a String, trying a few common encodings. Reads
    /// may cut a multi-byte character in half at the byte limit, so each
    /// encoding is retried after dropping up to a few trailing bytes.
    private nonisolated static func decode(_ data: Data) throws -> String {
        let gb18030 = String.Encoding(rawValue:
            CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let encodings: [String.Encoding] = [.utf8, gb18030, .isoLatin1]

        for enc in encodings {
            let maxDrop = min(4, data.count)
            for drop in 0..<maxDrop {
                try Task.checkCancellation()
                let slice = data.subdata(in: 0..<(data.count - drop))
                if let s = String(data: slice, encoding: enc), !s.isEmpty {
                    return s
                }
            }
        }
        // Lossy fallback — never fails, replaces invalid bytes.
        return String(decoding: data, as: UTF8.self)
    }

    private func load(url: URL) {
        loadTask?.cancel()
        loadGeneration &+= 1
        let generation = loadGeneration
        let limit = SettingsManager.shared.textPreviewByteLimit
        currentURL = url
        previewMessage = nil
        panel?.title = url.lastPathComponent
        textView?.string = ""
        updateOverlay(url: url, limit: nil, totalBytes: 0)
        loadTask = Task { [weak self] in
            do {
                let result = try await BackgroundWork.run {
                    try Self.loadText(from: url, limit: limit)
                }
                guard !Task.isCancelled, let self,
                      self.loadGeneration == generation, self.currentURL == url else { return }
                if case .file(let text) = result.content {
                    self.textView?.string = text
                } else {
                    self.previewMessage = result
                }
                self.textView?.scroll(NSPoint.zero)
                self.updateOverlay(url: url, limit: result.truncated ? limit : nil, totalBytes: result.totalBytes)
                self.loadTask = nil
            } catch {
                // Cancellation must not replace a newer preview or reopen a closed one.
            }
        }
    }

    // MARK: Panel lifecycle

    nonisolated func windowShouldClose(_ sender: NSWindow) -> Bool {
        MainActor.assumeIsolated { close() }
        return false
    }

    private func show(url: URL) {
        let isFirstShow = (panel == nil)
        if panel == nil {
            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
                styleMask: [.titled, .closable, .resizable, .utilityWindow],
                backing: .buffered,
                defer: false
            )
            p.isFloatingPanel = true
            p.becomesKeyOnlyIfNeeded = false
            p.level = .floating
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.isMovableByWindowBackground = true
            p.animationBehavior = .utilityWindow
            p.minSize = NSSize(width: 300, height: 250)
            p.delegate = self

            guard let contentView = p.contentView else { return }

            let scroll = NSScrollView(frame: contentView.bounds)
            scroll.autoresizingMask = [.width, .height]
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = false
            scroll.borderType = .noBorder
            scroll.drawsBackground = true

            let tv = NSTextView(frame: contentView.bounds)
            tv.isEditable = false
            tv.isSelectable = true
            tv.isRichText = false
            tv.drawsBackground = true
            tv.backgroundColor = .textBackgroundColor
            tv.textColor = .textColor
            tv.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            tv.textContainerInset = NSSize(width: 8, height: 8)
            tv.isAutomaticQuoteSubstitutionEnabled = false
            tv.isAutomaticSpellingCorrectionEnabled = false
            tv.autoresizingMask = [.width]
            tv.isVerticallyResizable = true
            tv.isHorizontallyResizable = false
            tv.textContainer?.widthTracksTextView = true
            tv.minSize = NSSize(width: 0, height: 0)
            tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                height: CGFloat.greatestFiniteMagnitude)

            scroll.documentView = tv
            contentView.addSubview(scroll)

            self.panel = p
            self.scrollView = scroll
            self.textView = tv
            installOverlay(on: contentView)
        }

        load(url: url)

        if isFirstShow, let panel = panel {
            let referenceWindow = NSApp.mainWindow ?? NSApp.keyWindow
            let screen = referenceWindow?.screen ?? NSScreen.main
            if let visibleFrame = screen?.visibleFrame {
                panel.setFrame(visibleFrame, display: false)
            }
        } else if let mainWindow = NSApp.mainWindow ?? NSApp.keyWindow {
            let mainFrame = mainWindow.frame
            let panelSize = panel?.frame.size ?? NSSize(width: 600, height: 500)
            let x = mainFrame.midX - panelSize.width / 2
            let y = mainFrame.midY - panelSize.height / 2
            panel?.setFrameOrigin(NSPoint(x: x, y: y))
        } else {
            panel?.center()
        }

        panel?.alphaValue = 0
        panel?.orderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel?.animator().alphaValue = 1
        }

        isVisible = true
        NSApp.mainWindow?.makeKey()
    }

    func close() {
        guard let panel = panel, isVisible else { return }
        loadTask?.cancel()
        loadTask = nil
        loadGeneration &+= 1
        isVisible = false
        currentURL = nil
        previewMessage = nil
        truncatedSizes = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            MainActor.assumeIsolated {
                panel.animator().alphaValue = 0
            }
        }, completionHandler: {
            MainActor.assumeIsolated {
                panel.orderOut(nil)
                panel.alphaValue = 1
            }
        })
    }

    // MARK: Overlay HUD

    private func installOverlay(on contentView: NSView) {
        let bar = NSVisualEffectView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.material = .hudWindow
        bar.blendingMode = .withinWindow
        bar.state = .active
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 10
        bar.layer?.masksToBounds = true

        let name = NSTextField(labelWithString: "")
        name.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        name.textColor = .labelColor
        name.alignment = .center
        name.lineBreakMode = .byTruncatingMiddle
        name.maximumNumberOfLines = 1
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let info = NSTextField(labelWithString: "")
        info.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        info.textColor = .secondaryLabelColor
        info.alignment = .center

        let stack = NSStackView(views: [name, info])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        bar.addSubview(stack)
        contentView.addSubview(bar)

        NSLayoutConstraint.activate([
            bar.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            bar.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20),
            bar.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 20),
            bar.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -20),

            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: bar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
        ])

        self.overlayView = bar
        self.nameLabel = name
        self.infoLabel = info
    }

    private func updateOverlay(url: URL, limit: Int?, totalBytes: Int) {
        nameLabel?.stringValue = url.lastPathComponent
        truncatedSizes = nil
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        if totalBytes > 0 {
            let sizeText = formatter.string(fromByteCount: Int64(totalBytes))
            if let limit {
                truncatedSizes = (sizeText, formatter.string(fromByteCount: Int64(limit)))
            } else {
                infoLabel?.stringValue = sizeText
            }
        } else {
            infoLabel?.stringValue = ""
        }
        refreshLanguage()
        infoLabel?.isHidden = (infoLabel?.stringValue.isEmpty ?? true)
    }
}
