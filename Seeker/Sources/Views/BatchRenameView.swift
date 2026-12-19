import SwiftUI
import AppKit

/// Sheet that batch-renames a set of files. Three modes (find/replace,
/// numbered sequence, EXIF-date) with a live preview of old → new names.
/// On confirm it applies the renames and reports the resulting `(old,
/// new)` pairs via `onComplete` so the host can refresh and offer undo.
struct BatchRenameView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var renamer: BatchRenamer
    @State private var isApplying = false
    @State private var useCurrentDirectory: Bool
    @FocusState private var isFindFocused: Bool

    private let selectedURLs: [URL]
    private let currentDirectoryURLs: [URL]

    /// Called after a successful apply with the renamed pairs.
    let onComplete: ([(from: URL, to: URL)]) -> Void

    init(urls: [URL], onComplete: @escaping ([(from: URL, to: URL)]) -> Void) {
        selectedURLs = urls
        currentDirectoryURLs = []
        _useCurrentDirectory = State(initialValue: false)
        _renamer = State(initialValue: BatchRenamer(urls: urls))
        self.onComplete = onComplete
    }

    init(
        selectedURLs: [URL],
        currentDirectoryURLs: [URL],
        initialUseCurrentDirectory: Bool,
        onComplete: @escaping ([(from: URL, to: URL)]) -> Void
    ) {
        self.selectedURLs = selectedURLs
        self.currentDirectoryURLs = currentDirectoryURLs
        let useDirectory = initialUseCurrentDirectory || selectedURLs.isEmpty
        _useCurrentDirectory = State(initialValue: useDirectory)
        _renamer = State(initialValue: BatchRenamer(
            urls: useDirectory ? currentDirectoryURLs : selectedURLs
        ))
        self.onComplete = onComplete
    }

    private static let datePresets = ["yyyy-MM-dd", "yyMMdd", "yyyyMMdd", "yyyy-MM-dd_HHmmss"]

    private var previews: [BatchRenamer.Preview] { renamer.previewRows }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            modePicker
            Divider()
            if !currentDirectoryURLs.isEmpty {
                scopePicker
                Divider()
            }
            options
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            Divider()
            extensionFilter
            Divider()
            previewList
            Divider()
            footer
        }
        .frame(width: 640, height: 560)
        .controlSize(.small)
        .background(Color(nsColor: .windowBackgroundColor))
        .disabled(isApplying)
        .onAppear {
            refresh()
            if renamer.mode == .findReplace {
                DispatchQueue.main.async { isFindFocused = true }
            }
        }
        .onDisappear { renamer.cancelPendingWork() }
        .interactiveDismissDisabled(isApplying)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "character.cursor.ibeam")
                .font(.system(size: 16))
                .foregroundColor(.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(localized("Batch Rename"))
                    .font(.system(size: 13, weight: .semibold))
                Text(itemCountText)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button { close() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary.opacity(0.6))
            }
            .buttonStyle(.borderless)
            .disabled(isApplying)
            .help(localized("Close Batch Rename"))
            .accessibilityLabel(localized("Close Batch Rename"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.04))
    }

    private var modePicker: some View {
        Picker("", selection: Binding(
            get: { renamer.mode },
            set: { renamer.mode = $0; refresh() }
        )) {
            ForEach(BatchRenamer.Mode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var extensionFilter: some View {
        HStack(spacing: 8) {
            Text(localized("Extensions"))
                .font(.system(size: 11))
                .frame(width: 70, alignment: .trailing)
            TextField(localized("All extensions (e.g. jpg, png)"), text: Binding(
                get: { renamer.extensionFilter },
                set: { renamer.extensionFilter = $0; refresh() }
            ))
            .modifier(RenameTextFieldStyle())
            .accessibilityLabel(localized("Extension Filter"))
            if !renamer.extensionFilter.isEmpty {
                Button {
                    renamer.extensionFilter = ""
                    refresh()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundColor(.secondary)
                .help(localized("Clear Extension Filter"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var scopePicker: some View {
        let selection = Binding(
            get: { useCurrentDirectory },
            set: { newValue in
                useCurrentDirectory = newValue
                renamer.urls = newValue ? currentDirectoryURLs : selectedURLs
                refresh()
                if renamer.mode == .findReplace {
                    DispatchQueue.main.async { isFindFocused = true }
                }
            }
        )

        return HStack(spacing: 8) {
            Toggle(localized("Rename all files in current directory"), isOn: selection)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .frame(width: 70, alignment: .trailing)
            Button {
                selection.wrappedValue.toggle()
            } label: {
                Text(localized("Rename all files in current directory"))
            }
            .buttonStyle(.plain)
            .padding(.leading, 6)
            .accessibilityHidden(true)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11))
        .disabled(selectedURLs.isEmpty)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .help(selectedURLs.isEmpty
            ? localized("No selection; all files in the current directory are included.")
            : localized("Switch between the selected items and all files directly in the current directory."))
    }

    private var itemCountText: String {
        let count = renamer.filteredURLs.count
        let total = renamer.urls.count
        let itemText = localized(count == 1 ? "%@ item" : "%@ items", count)
        return count == total ? itemText : localized("%@ of %@", itemText, total)
    }

    // MARK: - Options per mode

    @ViewBuilder
    private var options: some View {
        switch renamer.mode {
        case .findReplace: findReplaceOptions
        case .sequence: sequenceOptions
        case .exifDate: exifOptions
        }
    }

    private var findReplaceOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(localized("Find"))
                    .font(.system(size: 11))
                    .frame(width: 70, alignment: .trailing)
                TextField(renamer.useRegex ? localized("regular expression") : localized("text to find"), text: Binding(
                    get: { renamer.find }, set: { renamer.find = $0; refresh() }
                ))
                .modifier(RenameTextFieldStyle())
                .accessibilityLabel(localized("Find"))
                .focused($isFindFocused)
            }
            labeledField(localized("Replace"), text: Binding(
                get: { renamer.replacement }, set: { renamer.replacement = $0; refresh() }
            ), placeholder: localized("replacement"))
            HStack(spacing: 16) {
                Toggle(localized("Ignore case"), isOn: Binding(
                    get: { renamer.ignoreCase }, set: { renamer.ignoreCase = $0; refresh() }
                ))
                Toggle(localized("Regular expression"), isOn: Binding(
                    get: { renamer.useRegex }, set: { renamer.useRegex = $0; refresh() }
                ))
            }
            .toggleStyle(.checkbox)
            .font(.system(size: 11))
            .padding(.leading, 78)

            if renamer.useRegex {
                Text(localized("Use $1, $2… for capture groups. Zero-pad with ${1:02d} (e.g. \"1\" → \"01\")."))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 84)
            }
        }
    }

    private var sequenceOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            labeledField(localized("Prefix"), text: Binding(
                get: { renamer.prefix }, set: { renamer.prefix = $0; refresh() }
            ), placeholder: localized("optional"))
            labeledField(localized("Suffix"), text: Binding(
                get: { renamer.suffix }, set: { renamer.suffix = $0; refresh() }
            ), placeholder: localized("optional (before extension)"))
            HStack(spacing: 8) {
                Text(localized("Start at"))
                    .font(.system(size: 11))
                    .frame(width: 70, alignment: .trailing)
                Stepper(value: Binding(
                    get: { renamer.startNumber },
                    set: { renamer.startNumber = max(0, $0); refresh() }
                ), in: 0...1_000_000) {
                    Text("\(renamer.startNumber)")
                        .font(.system(size: 11))
                        .monospacedDigit()
                }
                Text(localized("Numbers are zero-padded to the same width."))
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
        }
    }

    private var exifOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(localized("Date format"))
                    .font(.system(size: 11))
                    .frame(width: 70, alignment: .trailing)
                TextField("yyyy-MM-dd", text: Binding(
                    get: { renamer.dateFormat }, set: { renamer.dateFormat = $0; refresh() }
                ))
                .modifier(RenameTextFieldStyle())
                .accessibilityLabel(localized("Date format"))
                .frame(maxWidth: 180)
            }
            HStack(spacing: 6) {
                ForEach(Self.datePresets, id: \.self) { preset in
                    Button(preset) { renamer.dateFormat = preset; refresh() }
                        .buttonStyle(.borderless)
                        .font(.system(size: 9))
                }
            }
            .padding(.leading, 84)
            HStack(spacing: 8) {
                Text(localized("Separator"))
                    .font(.system(size: 11))
                    .frame(width: 70, alignment: .trailing)
                Toggle("", isOn: Binding(
                    get: { renamer.useSeparator }, set: { renamer.useSeparator = $0; refresh() }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .accessibilityLabel(localized("Use separator"))
                TextField("-", text: Binding(
                    get: { renamer.separator }, set: { renamer.separator = $0; refresh() }
                ))
                .modifier(RenameTextFieldStyle())
                .accessibilityLabel(localized("Separator"))
                .frame(width: 50)
                .disabled(!renamer.useSeparator)
                Text(localized("date %@sequence", renamer.useSeparator ? renamer.separator : ""))
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
            HStack(spacing: 8) {
                Text(localized("Start at"))
                    .font(.system(size: 11))
                    .frame(width: 70, alignment: .trailing)
                Stepper(value: Binding(
                    get: { renamer.dateStartNumber },
                    set: { renamer.dateStartNumber = max(0, $0); refresh() }
                ), in: 0...1_000_000) {
                    Text("\(renamer.dateStartNumber)")
                        .font(.system(size: 11))
                        .monospacedDigit()
                }
                if renamer.isLoadingDates {
                    ProgressView().controlSize(.small)
                    Text(localized("Reading dates…"))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
            }
            Text(localized("Date is read from the image's EXIF capture time, or the file's creation date if there is no EXIF."))
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 84)
        }
    }

    private func labeledField(_ label: String, text: Binding<String>, placeholder: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .frame(width: 70, alignment: .trailing)
            TextField(placeholder, text: text)
                .modifier(RenameTextFieldStyle())
                .accessibilityLabel(label)
        }
    }

    // MARK: - Preview

    private var previewList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(previews) { row in
                    HStack(spacing: 8) {
                        Text(row.oldName)
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 8))
                            .foregroundColor(.secondary)
                        Group {
                            if let error = row.error {
                                Text(error)
                                    .foregroundColor(.red)
                            } else {
                                Text(row.newName)
                                    .foregroundColor(row.changed ? .primary : .secondary)
                                    .fontWeight(row.changed ? .medium : .regular)
                            }
                        }
                        .font(.system(size: 10))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 3)
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Text(summary)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
            Spacer()
            Button(localized("Cancel")) { close() }
                .keyboardShortcut(.cancelAction)
                .disabled(isApplying)
            Button(isApplying ? localized("Renaming…") : localized("Rename")) { apply() }
                .keyboardShortcut(.defaultAction)
                .disabled(isApplying || !renamer.canApply)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var summary: String {
        if renamer.isPreviewLoading { return localized("Updating preview…") }
        let changed = previews.filter { $0.changed }.count
        let errors = previews.filter { $0.errorKey != nil }.count
        if errors > 0 {
            return localized(errors == 1 ? "%@ to rename · %@ problem" : "%@ to rename · %@ problems", changed, errors)
        }
        return localized("%@ of %@ will be renamed", changed, previews.count)
    }

    // MARK: - Actions

    private func refresh() {
        renamer.requestPreview()
    }

    private func close() {
        renamer.cancelPendingWork()
        dismiss()
    }

    private func apply() {
        guard !isApplying, renamer.canApply else { return }
        isApplying = true
        Task {
            let result = await renamer.apply()
            isApplying = false
            if !result.errors.isEmpty {
                let alert = NSAlert()
                alert.messageText = localized("Some files could not be renamed")
                alert.informativeText = result.errors.prefix(10).joined(separator: "\n")
                alert.alertStyle = .warning
                alert.addButton(withTitle: localized("OK"))
                alert.runModal()
            }
            if !result.renamed.isEmpty {
                onComplete(result.renamed)
                dismiss()
            }
        }
    }
}

private struct RenameTextFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 11))
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
